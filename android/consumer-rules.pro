# WorkManager creates its Room database by reflection. The rule in Room 2.6 keeps the class but
# not its constructor, so with Android Gradle Plugin 9 a shrunk app crashes when it starts.
-keep class * extends androidx.room.RoomDatabase { void <init>(); }
