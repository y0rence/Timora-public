package com.timora.nativeapp.data

import org.junit.Assert.*
import org.junit.Test
import java.util.concurrent.atomic.AtomicInteger

private class MapBacking(initial: Map<String, String> = emptyMap()) : KeyValueBacking {
    val data = LinkedHashMap(initial)
    val replaceCalls = AtomicInteger()
    override fun all() = data.toMap()
    override fun get(key: String) = data[key]
    override fun put(key: String, value: String) { data[key] = value }
    override fun remove(key: String) { data.remove(key) }
    override fun clear() = data.clear()
    override fun replace(add: Map<String, String>, remove: Collection<String>) {
        replaceCalls.incrementAndGet(); remove.forEach(data::remove); data.putAll(add)
    }
}

/** Не настоящее шифрование — только проверка привязки к имени, как у AES-GCM с AAD. */
private class TaggedCipher : ValueCipher {
    override fun seal(name: String, plain: String) = "sealed|${name.length}|$name|$plain"
    override fun open(name: String, sealed: String): String {
        val parts = sealed.split("|", limit = 4)
        require(parts.size == 4 && parts[2] == name) { "Значение привязано к другому имени" }
        return parts[3]
    }
}

class EncryptedStoreTest {
    private fun store(backing: MapBacking = MapBacking()) = EncryptedPrefsStore(backing, TaggedCipher()) to backing

    @Test fun slotNamesHideWhatIsStored() {
        val (store, backing) = store()
        store.put("grades:ivanov.student", "[]"); store.put("account", "{}")
        assertEquals(2, backing.data.size)
        assertTrue(backing.data.keys.all { it.startsWith("h1:") && it.length == 3 + 64 })
        assertTrue(backing.data.keys.none { "ivanov" in it || "grades" in it || "account" in it })
    }

    @Test fun slotIsStableAndDistinct() {
        assertEquals(EncryptedPrefsStore.slot("group"), EncryptedPrefsStore.slot("group"))
        assertNotEquals(EncryptedPrefsStore.slot("group"), EncryptedPrefsStore.slot("groups"))
        assertNotEquals(EncryptedPrefsStore.slot("schedule:1:a:1:b:2026-10-12"), EncryptedPrefsStore.slot("schedule:1:a:1:b:2026-10-13"))
    }

    @Test fun roundTripRemoveAndClear() {
        val (store, backing) = store()
        assertNull(store.get("missing"))
        store.put("a", "1"); store.put("b", "2"); store.put("a", "3")
        assertEquals("3", store.get("a")); assertEquals("2", store.get("b"))
        store.remove("a")
        assertNull(store.get("a")); assertEquals("2", store.get("b"))
        store.clear()
        assertNull(store.get("b")); assertTrue(backing.data.isEmpty())
    }

    @Test fun legacyPlainNamedEntriesAreRenamedWithoutLosingData() {
        val cipher = TaggedCipher()
        val legacy = MapBacking(mapOf("account" to cipher.seal("account", "{\"a\":1}"),
            "grades:ivanov.student" to cipher.seal("grades:ivanov.student", "[5]")))
        val (store, backing) = store(legacy)
        assertEquals("{\"a\":1}", store.get("account"))
        assertEquals("[5]", store.get("grades:ivanov.student"))
        assertTrue(backing.data.keys.all { it.startsWith("h1:") })
        assertEquals(1, backing.replaceCalls.get())                    // миграция одной атомарной заменой
        store.put("new", "x"); store.get("account")
        assertEquals(1, backing.replaceCalls.get())                    // повторно не запускается
    }

    @Test fun mixedStoreMigratesOnlyOldEntries() {
        val cipher = TaggedCipher()
        val ready = EncryptedPrefsStore.slot("done")
        val backing = MapBacking(mapOf(ready to cipher.seal("done", "kept"), "old" to cipher.seal("old", "moved")))
        val (store, _) = store(backing)
        assertEquals("moved", store.get("old")); assertEquals("kept", store.get("done"))
        assertEquals(setOf(ready, EncryptedPrefsStore.slot("old")), backing.data.keys)
    }

    @Test fun valueCopiedUnderAnotherNameCannotBeOpened() {
        val (store, backing) = store()
        store.put("account", "secret")
        backing.data[EncryptedPrefsStore.slot("device.token")] = backing.data.getValue(EncryptedPrefsStore.slot("account"))
        try { store.get("device.token"); fail("подмена имени должна ломаться") } catch (_: IllegalArgumentException) { }
    }

    @Test fun emptyStoreNeedsNoMigration() {
        val (store, backing) = store()
        assertNull(store.get("x"))
        assertEquals(0, backing.replaceCalls.get())
    }
}
