# Keep ONNX Runtime JNI & Java API
-keep class ai.onnxruntime.** { *; }
-dontwarn ai.onnxruntime.**

# Keep zxing-cpp JNI & Kotlin API
-keep class zxingcpp.** { *; }
-dontwarn zxingcpp.**

# Keep Pigeon generated bridge & native host classes
-keep class io.piiredactor.mobile.** { *; }

# Keep AndroidX Biometric & CameraX reflection targets
-keep class androidx.biometric.** { *; }
-keep class androidx.camera.** { *; }
-dontwarn androidx.camera.**
