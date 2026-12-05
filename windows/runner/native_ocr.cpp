#include "native_ocr.h"

#include <flutter/method_channel.h>
#include <flutter/standard_method_codec.h>
#include <dwmapi.h>

#include <winrt/Windows.Foundation.h>
#include <winrt/Windows.Foundation.Collections.h>
#include <winrt/Windows.Globalization.h>
#include <winrt/Windows.Graphics.Imaging.h>
#include <winrt/Windows.Media.Ocr.h>
#include <winrt/Windows.Storage.Streams.h>
#include <winrt/base.h>

#include <memory>
#include <cstring>
#include <functional>
#include <mutex>
#include <string>
#include <thread>
#include <vector>

namespace {
namespace wgi = winrt::Windows::Graphics::Imaging;
namespace wmo = winrt::Windows::Media::Ocr;
namespace wss = winrt::Windows::Storage::Streams;
using flutter::EncodableList;
using flutter::EncodableMap;
using flutter::EncodableValue;
using OcrResult = flutter::MethodResult<EncodableValue>;

constexpr char kChannelName[] = "filarithm/windows_ocr";
constexpr char kNoLanguagePack[] =
    "Windows OCR is unavailable. Install an Optical character recognition "
    "language feature in Windows Language & region settings.";

struct EngineGate {
  std::mutex mutex;
  flutter::FlutterEngine* engine = nullptr;
};

std::shared_ptr<EngineGate>& Gate() {
  static std::shared_ptr<EngineGate> gate = std::make_shared<EngineGate>();
  return gate;
}

void PostToEngine(const std::shared_ptr<EngineGate>& gate,
                  std::function<void()> task) {
  std::lock_guard<std::mutex> lock(gate->mutex);
  if (gate->engine == nullptr) return;
  gate->engine->PostPlatformThreadTask(
      [task = std::move(task)]() mutable { task(); });
}

std::string ToUtf8(winrt::hstring const& value) { return winrt::to_string(value); }

wmo::OcrEngine CreateEngine() {
  if (auto engine = wmo::OcrEngine::TryCreateFromUserProfileLanguages()) {
    return engine;
  }
  auto languages = wmo::OcrEngine::AvailableRecognizerLanguages();
  if (languages.Size() == 0) return nullptr;
  return wmo::OcrEngine::TryCreateFromLanguage(languages.GetAt(0));
}

wgi::SoftwareBitmap DecodePng(std::vector<uint8_t> const& png) {
  wss::InMemoryRandomAccessStream stream;
  {
    wss::DataWriter writer(stream);
    writer.WriteBytes(winrt::array_view<uint8_t const>(
        png.data(), png.data() + png.size()));
    writer.StoreAsync().get();
    writer.DetachStream();
  }
  stream.Seek(0);
  auto decoder = wgi::BitmapDecoder::CreateAsync(stream).get();
  auto bitmap = decoder.GetSoftwareBitmapAsync().get();
  if (bitmap.BitmapPixelFormat() != wgi::BitmapPixelFormat::Bgra8 ||
      bitmap.BitmapAlphaMode() == wgi::BitmapAlphaMode::Straight) {
    bitmap = wgi::SoftwareBitmap::Convert(bitmap, wgi::BitmapPixelFormat::Bgra8,
                                          wgi::BitmapAlphaMode::Premultiplied);
  }
  return bitmap;
}

void PostError(const std::shared_ptr<EngineGate>& gate,
               std::shared_ptr<OcrResult> result,
               std::string code,
               std::string message) {
  PostToEngine(gate, [result = std::move(result), code = std::move(code),
                      message = std::move(message)]() {
    result->Error(code, message);
  });
}

void HandleAvailability(const std::shared_ptr<EngineGate>& gate,
                        std::shared_ptr<OcrResult> result) {
  try {
    EncodableList languages;
    for (auto const& language : wmo::OcrEngine::AvailableRecognizerLanguages()) {
      languages.push_back(EncodableValue(ToUtf8(language.LanguageTag())));
    }
    const auto available = languages.size() > 0 && CreateEngine() != nullptr;
    PostToEngine(gate, [result = std::move(result), available,
                        languages = std::move(languages)]() {
      EncodableMap response{
          {EncodableValue("available"), EncodableValue(available)},
          {EncodableValue("languages"), EncodableValue(languages)},
      };
      if (!available) {
        response[EncodableValue("reason")] =
            EncodableValue(std::string(kNoLanguagePack));
      }
      result->Success(EncodableValue(response));
    });
  } catch (winrt::hresult_error const& error) {
    PostError(gate, std::move(result), "winrt_error", ToUtf8(error.message()));
  } catch (...) {
    PostError(gate, std::move(result), "ocr_failed",
              "Windows OCR availability check failed.");
  }
}

void HandleRecognize(const std::shared_ptr<EngineGate>& gate,
                     std::shared_ptr<OcrResult> result,
                     std::vector<uint8_t> png) {
  try {
    if (png.empty()) {
      PostError(gate, std::move(result), "bad_args", "PNG bytes are empty.");
      return;
    }
    auto ocr = CreateEngine();
    if (!ocr) {
      PostError(gate, std::move(result), "no_engine", kNoLanguagePack);
      return;
    }
    auto bitmap = DecodePng(png);
    auto recognized = ocr.RecognizeAsync(bitmap).get();
    std::string text;
    for (auto const& line : recognized.Lines()) {
      if (!text.empty()) text.push_back('\n');
      text += ToUtf8(line.Text());
    }
    PostToEngine(gate, [result = std::move(result), text = std::move(text)]() {
      result->Success(EncodableValue(text));
    });
  } catch (winrt::hresult_error const& error) {
    PostError(gate, std::move(result), "winrt_error", ToUtf8(error.message()));
  } catch (...) {
    PostError(gate, std::move(result), "ocr_failed",
              "Windows OCR could not process the image.");
  }
}

// Take one in-memory snapshot of the monitor behind the scanner. The user
// chooses what to keep in Flutter before any pixels are written to disk.
void CaptureMonitor(HWND window, OcrResult& result) {
  MONITORINFO monitor{};
  monitor.cbSize = sizeof(monitor);
  if (!GetMonitorInfo(MonitorFromWindow(window, MONITOR_DEFAULTTONEAREST),
                      &monitor)) {
    result.Error("screen_unavailable", "Could not find the scanner's display.");
    return;
  }
  const auto& bounds = monitor.rcMonitor;
  const int width = bounds.right - bounds.left;
  const int height = bounds.bottom - bounds.top;
  if (width <= 0 || height <= 0 ||
      static_cast<int64_t>(width) * height > 40000000) {
    result.Error("screen_size", "This display is too large to capture.");
    return;
  }
  BITMAPINFO bitmap_info{};
  auto& header = bitmap_info.bmiHeader;
  header.biSize = sizeof(header);
  header.biWidth = width;
  header.biHeight = -height;  // Top-down pixel rows.
  header.biPlanes = 1;
  header.biBitCount = 24;
  header.biCompression = BI_RGB;
  const int stride = (width * 3 + 3) & ~3;
  header.biSizeImage = static_cast<DWORD>(stride * height);

  const bool maximized = IsZoomed(window) != 0;
  BOOL previous_transitions = FALSE;
  const bool can_restore_transitions = SUCCEEDED(DwmGetWindowAttribute(
      window, DWMWA_TRANSITIONS_FORCEDISABLED, &previous_transitions,
      sizeof(previous_transitions)));
  if (can_restore_transitions) {
    const BOOL disabled = TRUE;
    DwmSetWindowAttribute(window, DWMWA_TRANSITIONS_FORCEDISABLED,
                          &disabled, sizeof(disabled));
  }
  ShowWindow(window, SW_HIDE);
  // The compositor can retain the old window during its hide animation.
  Sleep(320);
  DwmFlush();
  HDC screen = GetDC(nullptr);
  HDC memory = screen ? CreateCompatibleDC(screen) : nullptr;
  void* pixels = nullptr;
  HBITMAP bitmap = memory ? CreateDIBSection(screen, &bitmap_info,
                          DIB_RGB_COLORS, &pixels, nullptr, 0) : nullptr;
  HGDIOBJ old = bitmap ? SelectObject(memory, bitmap) : nullptr;
  const bool captured = old && old != HGDI_ERROR && pixels &&
      BitBlt(memory, 0, 0, width, height, screen, bounds.left, bounds.top,
             SRCCOPY | CAPTUREBLT);
  ShowWindow(window, maximized ? SW_SHOWMAXIMIZED : SW_SHOWNORMAL);
  if (can_restore_transitions) {
    DwmSetWindowAttribute(window, DWMWA_TRANSITIONS_FORCEDISABLED,
                          &previous_transitions, sizeof(previous_transitions));
  }
  SetForegroundWindow(window);

  if (captured) {
    BITMAPFILEHEADER file_header{};
    file_header.bfType = 0x4D42;
    file_header.bfOffBits = sizeof(file_header) + sizeof(header);
    file_header.bfSize = file_header.bfOffBits + header.biSizeImage;
    std::vector<uint8_t> bytes(file_header.bfSize);
    std::memcpy(bytes.data(), &file_header, sizeof(file_header));
    std::memcpy(bytes.data() + sizeof(file_header), &header, sizeof(header));
    std::memcpy(bytes.data() + file_header.bfOffBits, pixels, header.biSizeImage);
    result.Success(EncodableValue(EncodableMap{
        {EncodableValue("bmp"), EncodableValue(std::move(bytes))},
        {EncodableValue("width"), EncodableValue(width)},
        {EncodableValue("height"), EncodableValue(height)},
    }));
  } else {
    result.Error("screen_capture_failed", "Could not take a display snapshot.");
  }
  if (old && old != HGDI_ERROR) SelectObject(memory, old);
  if (bitmap) DeleteObject(bitmap);
  if (memory) DeleteDC(memory);
  if (screen) ReleaseDC(nullptr, screen);
}
}  // namespace

void RegisterNativeOcrHandler(flutter::FlutterEngine* engine, HWND window) {
  if (engine == nullptr) return;
  const auto gate = Gate();
  {
    std::lock_guard<std::mutex> lock(gate->mutex);
    gate->engine = engine;
  }
  auto channel = std::make_unique<flutter::MethodChannel<EncodableValue>>(
      engine->messenger(), kChannelName,
      &flutter::StandardMethodCodec::GetInstance());
  channel->SetMethodCallHandler(
      [gate, window](const flutter::MethodCall<EncodableValue>& call,
               std::unique_ptr<OcrResult> result) {
        if (call.method_name() == "captureMonitor") {
          CaptureMonitor(window, *result);
          return;
        }
        auto shared_result = std::shared_ptr<OcrResult>(std::move(result));
        if (call.method_name() == "availability") {
          std::thread([gate, result = std::move(shared_result)]() mutable {
            winrt::init_apartment(winrt::apartment_type::multi_threaded);
            HandleAvailability(gate, std::move(result));
            winrt::uninit_apartment();
          }).detach();
          return;
        }
        if (call.method_name() != "recognize") {
          shared_result->NotImplemented();
          return;
        }
        const auto* arguments = std::get_if<EncodableMap>(call.arguments());
        if (arguments == nullptr) {
          shared_result->Error("bad_args", "Expected a map of arguments.");
          return;
        }
        const auto entry = arguments->find(EncodableValue("png"));
        if (entry == arguments->end()) {
          shared_result->Error("bad_args", "PNG bytes are missing.");
          return;
        }
        const auto* bytes = std::get_if<std::vector<uint8_t>>(&entry->second);
        if (bytes == nullptr) {
          shared_result->Error("bad_args", "PNG must be a Uint8List.");
          return;
        }
        std::thread([gate, result = std::move(shared_result), png = *bytes]() mutable {
          winrt::init_apartment(winrt::apartment_type::multi_threaded);
          HandleRecognize(gate, std::move(result), std::move(png));
          winrt::uninit_apartment();
        }).detach();
      });
  channel.release();
}

void ShutdownNativeOcrHandler() {
  const auto gate = Gate();
  std::lock_guard<std::mutex> lock(gate->mutex);
  gate->engine = nullptr;
}
