#include "native_ocr.h"

#include <flutter/method_channel.h>
#include <flutter/standard_method_codec.h>

#include <winrt/Windows.Foundation.h>
#include <winrt/Windows.Foundation.Collections.h>
#include <winrt/Windows.Globalization.h>
#include <winrt/Windows.Graphics.Imaging.h>
#include <winrt/Windows.Media.Ocr.h>
#include <winrt/Windows.Storage.Streams.h>
#include <winrt/base.h>

#include <memory>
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
}  // namespace

void RegisterNativeOcrHandler(flutter::FlutterEngine* engine) {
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
      [gate](const flutter::MethodCall<EncodableValue>& call,
               std::unique_ptr<OcrResult> result) {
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
