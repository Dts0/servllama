# Flutter loads this file for release shrinking. JNI entry points and callback
# interfaces are kept by mnn_engine's consumer-rules.pro; no app-wide keep rule
# is needed for the method-channel host or the Dart FFI speech libraries.

# Exported JNI symbols encode these class and method names, including the
# top-level file facade for nativeSetFilesDir.
-keep class com.mobiinfer.demo.LlamaEngine { *; }
-keep class com.mobiinfer.demo.LlamaEngineKt { *; }
