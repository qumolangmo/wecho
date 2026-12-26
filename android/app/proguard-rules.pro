# Keep AudioProcess methods called from JNI native code
-keepclassmembers class com.qumolangmo.wecho.AudioProcess {
    public void notifyScriptCompileError(java.lang.String);
}

# Shizuku user service: LoopbackUserService is loaded reflectively by
# ShizukuUserServiceStarter inside a privileged app_process, so its class
# name must survive R8 renaming; the AIDL interfaces carry the binder
# protocol and are resolved by descriptor on both sides.
-keep class com.qumolangmo.wecho.LoopbackUserService { *; }
-keep class com.qumolangmo.wecho.ILoopbackService { *; }
-keep class com.qumolangmo.wecho.ILoopbackService$* { *; }
-keep class com.qumolangmo.wecho.ILoopbackCallback { *; }
-keep class com.qumolangmo.wecho.ILoopbackCallback$* { *; }

