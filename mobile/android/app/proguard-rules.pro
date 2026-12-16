# Required by sqflite_sqlcipher: keeps the SQLCipher native binding intact
# once R8/ProGuard minification is enabled for release builds.
-keep class net.sqlcipher.** { *; }

# Required by flutter_local_notifications: keeps Gson-serialized scheduled
# notification models intact under R8 minification across device reboots.
-keep class com.dexterous.** { *; }
-keepattributes Signature
-keepattributes *Annotation*
