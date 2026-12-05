#ifndef FILARITHM_NATIVE_OCR_H_
#define FILARITHM_NATIVE_OCR_H_

#include <flutter/flutter_engine.h>
#include <windows.h>

void RegisterNativeOcrHandler(flutter::FlutterEngine* engine, HWND window);
void ShutdownNativeOcrHandler();

#endif  // FILARITHM_NATIVE_OCR_H_
