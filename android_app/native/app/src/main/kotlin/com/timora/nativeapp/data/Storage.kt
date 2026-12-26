package com.timora.nativeapp.data

import android.content.Context
import android.os.Build
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
import android.util.Base64
import java.security.KeyStore
import java.security.MessageDigest
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey
import javax.crypto.spec.GCMParameterSpec

/** Every persisted value, including cached grades and profile, is encrypted. */
interface SecretStore {
    fun get(name: String): String?
    fun put(name: String, value: String)
    fun remove(name: String)
    fun clear()
}

/** Сырое хранилище строк (SharedPreferences на телефоне, словарь в тестах). Записи — только синхронные. */
interface KeyValueBacking {
    fun all(): Map<String, String>
    fun get(key: String): String?
    fun put(key: String, value: String)
    fun remove(key: String)
    fun clear()
    /** Атомарная замена пачки записей (миграция): либо всё, либо ничего. */
    fun replace(add: Map<String, String>, remove: Collection<String>)
}

/** Шифрование значения с привязкой к имени (AAD): значение нельзя подсунуть под другое имя. */
interface ValueCipher {
    fun seal(name: String, plain: String): String
    fun open(name: String, sealed: String): String
}

/**
 * Зашифрованное хранилище. Значение — AES-256-GCM с ключом из Android Keystore; имя записи в файле — не настоящее имя, а
 * его SHA-256 (`h1:…`). Раньше имена лежали открыто и выдавали, что хранится: например, `grades:<логин ЭИОС>` показывал
 * логин даже тому, кто не может расшифровать значения (резервная копия, root-доступ к файлам).
 */
class EncryptedPrefsStore(private val backing: KeyValueBacking, private val cipher: ValueCipher) : SecretStore {
    companion object {
        const val PREFIX = "h1:"
        fun slot(name: String): String {
            val digest = MessageDigest.getInstance("SHA-256").digest(name.toByteArray(Charsets.UTF_8))
            return PREFIX + digest.joinToString("") { "%02x".format(it) }
        }
    }
    private val lock = Any()
    private var migrated = false

    /** Записи прежних версий (имя в открытом виде) переименовываются в `h1:…`: шифртекст привязан к настоящему имени и не меняется. */
    private fun migrate() {
        if (migrated) return
        val old = backing.all().filterKeys { !it.startsWith(PREFIX) }
        if (old.isNotEmpty()) backing.replace(old.mapKeys { slot(it.key) }, old.keys)
        migrated = true
    }
    override fun get(name: String): String? = synchronized(lock) {
        migrate()
        val sealed = backing.get(slot(name)) ?: return null
        cipher.open(name, sealed)
    }
    override fun put(name: String, value: String) = synchronized(lock) {
        migrate()
        backing.put(slot(name), cipher.seal(name, value))
    }
    override fun remove(name: String) = synchronized(lock) { migrate(); backing.remove(slot(name)) }
    override fun clear() = synchronized(lock) { backing.clear(); migrated = true }
}

private class SharedPrefsBacking(context: Context) : KeyValueBacking {
    private val prefs = context.getSharedPreferences("timora.native.encrypted.v1", Context.MODE_PRIVATE)
    override fun all(): Map<String, String> = prefs.all.mapNotNull { (k, v) -> (v as? String)?.let { k to it } }.toMap()
    override fun get(key: String) = prefs.getString(key, null)
    override fun put(key: String, value: String) { check(prefs.edit().putString(key, value).commit()) { "Не удалось сохранить данные" } }
    override fun remove(key: String) { check(prefs.edit().remove(key).commit()) { "Не удалось удалить данные" } }
    override fun clear() { check(prefs.edit().clear().commit()) { "Не удалось удалить данные" } }
    override fun replace(add: Map<String, String>, remove: Collection<String>) {
        val editor = prefs.edit()
        remove.forEach(editor::remove)
        add.forEach { (k, v) -> editor.putString(k, v) }
        check(editor.commit()) { "Не удалось обновить хранилище" }
    }
}

private class KeystoreCipher : ValueCipher {
    private val alias = "timora.native.aes.v1"
    private fun key(): SecretKey {
        val store = KeyStore.getInstance("AndroidKeyStore").apply { load(null) }
        (store.getKey(alias, null) as? SecretKey)?.let { return it }
        fun generate(strongBox: Boolean) = KeyGenerator.getInstance(KeyProperties.KEY_ALGORITHM_AES, "AndroidKeyStore").apply {
            val spec = KeyGenParameterSpec.Builder(alias, KeyProperties.PURPOSE_ENCRYPT or KeyProperties.PURPOSE_DECRYPT)
                .setBlockModes(KeyProperties.BLOCK_MODE_GCM)
                .setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE)
                .setRandomizedEncryptionRequired(true).setKeySize(256)
            // Отдельный чип защиты ключей (StrongBox), если он есть: ключ не извлечь даже из взломанной системы.
            if (strongBox && Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) spec.setIsStrongBoxBacked(true)
            init(spec.build())
        }.generateKey()
        // StrongBox есть не везде, а сообщают об этом по-разному (ProviderException, InvalidAlgorithmParameterException,
        // KeyStoreException…): при любом сбое пробуем обычный ключ Keystore, иначе ни одна запись в хранилище не пройдёт.
        // Класс StrongBoxUnavailableException есть только с Android 9 — ловим общий Exception: на 6–8 его упоминание
        // в catch могло бы уронить загрузку класса.
        return try { generate(strongBox = true) } catch (_: Exception) { generate(strongBox = false) }
    }
    override fun seal(name: String, plain: String): String {
        val cipher = Cipher.getInstance("AES/GCM/NoPadding").apply {
            init(Cipher.ENCRYPT_MODE, key())
            updateAAD(name.toByteArray(Charsets.UTF_8))
        }
        val encrypted = cipher.doFinal(plain.toByteArray(Charsets.UTF_8))
        return Base64.encodeToString(cipher.iv + encrypted, Base64.NO_WRAP)
    }
    override fun open(name: String, sealed: String): String {
        // A corrupt or invalidated Keystore is an explicit error; silently replacing it
        // could destroy the proof needed to renew a server-owned device identity.
        val packed = Base64.decode(sealed, Base64.NO_WRAP)
        require(packed.size >= 12 + 16) { "Повреждено защищённое хранилище" }
        return Cipher.getInstance("AES/GCM/NoPadding").apply {
            init(Cipher.DECRYPT_MODE, key(), GCMParameterSpec(128, packed.copyOfRange(0, 12)))
            updateAAD(name.toByteArray(Charsets.UTF_8))
        }.doFinal(packed.copyOfRange(12, packed.size)).toString(Charsets.UTF_8)
    }
}

/**
 * Хранилище приложения на телефоне. Интерфейс прежний — все вызовы (приложение, виджет, фоновая задача) остались как были.
 * UI, виджет и фоновая задача делят один ключ; блокировка внутри [EncryptedPrefsStore] общая для процесса.
 */
class KeystoreStore private constructor(private val delegate: EncryptedPrefsStore) : SecretStore by delegate {
    constructor(context: Context) : this(shared(context))
    private companion object {
        private var instance: EncryptedPrefsStore? = null
        @Synchronized fun shared(context: Context): EncryptedPrefsStore =
            instance ?: EncryptedPrefsStore(SharedPrefsBacking(context.applicationContext), KeystoreCipher()).also { instance = it }
    }
}
