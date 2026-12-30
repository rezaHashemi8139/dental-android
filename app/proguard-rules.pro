# Classes without a package keep the names in the dex short.
-repackageclasses
-allowaccessmodification
# The checks Kotlin adds for callers in Java, of which there are none.
-processkotlinnullchecks remove
# Tink only names these: annotations and libraries that are not in the app.
-dontwarn com.google.errorprone.annotations.**
-dontwarn javax.annotation.**
-dontwarn com.google.gson.**
-dontwarn androidx.annotation.**
