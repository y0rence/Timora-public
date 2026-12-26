# Domain JSON is parsed explicitly; no reflective serializers or embedded secrets.

# Отладочные логи не попадают в релиз: ни адреса, ни идентификаторы, ни тексты ошибок не пишутся в logcat.
-assumenosideeffects class android.util.Log {
    public static int v(...);
    public static int d(...);
    public static int i(...);
    public static int w(...);
}
# Имена исходных файлов в трассировках не нужны.
-renamesourcefileattribute SourceFile
-allowaccessmodification
