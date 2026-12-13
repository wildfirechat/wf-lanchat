#include "flutter_window.h"

#include <optional>

#include <objbase.h>
#include <shellapi.h>
#include <shlguid.h>
#include <shobjidl.h>

#include <cstdio>
#include <cstring>
#include <string>

#include "flutter/generated_plugin_registrant.h"

#include <desktop_multi_window/desktop_multi_window_plugin.h>
#include <flutter_webrtc/flutter_web_r_t_c_plugin.h>
#include <window_manager/window_manager_plugin.h>

namespace {

// 任务栏未读 overlay 图标。任务栏 API 不接管 HICON 生命周期，这里保留
// 当前图标并在替换/窗口销毁时释放。
HICON g_unread_overlay_icon = nullptr;
ITaskbarList3* g_taskbar = nullptr;

std::wstring Utf8ToWide(const std::string& text) {
  if (text.empty()) {
    return std::wstring();
  }
  const int length = MultiByteToWideChar(CP_UTF8, 0, text.data(),
                                         static_cast<int>(text.size()),
                                         nullptr, 0);
  std::wstring result(static_cast<size_t>(length), L'\0');
  MultiByteToWideChar(CP_UTF8, 0, text.data(),
                      static_cast<int>(text.size()), result.data(), length);
  return result;
}

ITaskbarList3* GetTaskbar() {
  if (g_taskbar != nullptr) {
    return g_taskbar;
  }
  ITaskbarList3* taskbar = nullptr;
  const HRESULT hr = CoCreateInstance(
      CLSID_TaskbarList, nullptr, CLSCTX_INPROC_SERVER, IID_ITaskbarList3,
      reinterpret_cast<void**>(&taskbar));
  if (FAILED(hr) || taskbar == nullptr) {
    return nullptr;
  }
  if (FAILED(taskbar->HrInit())) {
    taskbar->Release();
    return nullptr;
  }
  g_taskbar = taskbar;
  return g_taskbar;
}

// 画一个 32x32 的红底白字圆形角标（1~99，超过显示 99+）。
HICON CreateUnreadOverlayIcon(int count) {
  constexpr int kSize = 32;
  BITMAPV5HEADER header = {};
  header.bV5Size = sizeof(BITMAPV5HEADER);
  header.bV5Width = kSize;
  header.bV5Height = -kSize;  // 负数 = 自上而下，便于按行处理 alpha
  header.bV5Planes = 1;
  header.bV5BitCount = 32;
  header.bV5Compression = BI_BITFIELDS;
  header.bV5RedMask = 0x00FF0000;
  header.bV5GreenMask = 0x0000FF00;
  header.bV5BlueMask = 0x000000FF;
  header.bV5AlphaMask = 0xFF000000;

  void* bits = nullptr;
  HDC screen = GetDC(nullptr);
  if (screen == nullptr) {
    return nullptr;
  }
  HDC dc = CreateCompatibleDC(screen);
  if (dc == nullptr) {
    ReleaseDC(nullptr, screen);
    return nullptr;
  }
  HBITMAP color = CreateDIBSection(dc, reinterpret_cast<BITMAPINFO*>(&header),
                                   DIB_RGB_COLORS, &bits, nullptr, 0);
  if (color == nullptr || bits == nullptr) {
    if (color != nullptr) {
      DeleteObject(color);
    }
    DeleteDC(dc);
    ReleaseDC(nullptr, screen);
    return nullptr;
  }
  std::memset(bits, 0, kSize * kSize * 4);

  HGDIOBJ old_bitmap = SelectObject(dc, color);
  HBRUSH brush = CreateSolidBrush(RGB(229, 57, 53));
  HBRUSH old_brush = static_cast<HBRUSH>(SelectObject(dc, brush));
  HPEN pen = CreatePen(PS_SOLID, 1, RGB(229, 57, 53));
  HPEN old_pen = static_cast<HPEN>(SelectObject(dc, pen));
  Ellipse(dc, 1, 1, kSize - 1, kSize - 1);

  SetBkMode(dc, TRANSPARENT);
  SetTextColor(dc, RGB(255, 255, 255));
  HFONT font = CreateFontW(
      -18, 0, 0, 0, FW_BOLD, FALSE, FALSE, FALSE, DEFAULT_CHARSET,
      OUT_DEFAULT_PRECIS, CLIP_DEFAULT_PRECIS, CLEARTYPE_QUALITY,
      DEFAULT_PITCH, L"Segoe UI");
  HGDIOBJ old_font = SelectObject(dc, font);
  wchar_t label[8];
  if (count > 99) {
    wcscpy_s(label, _countof(label), L"99+");
  } else {
    swprintf_s(label, _countof(label), L"%d", count);
  }
  RECT text_rect = {0, 0, kSize, kSize};
  DrawTextW(dc, label, -1, &text_rect,
            DT_CENTER | DT_VCENTER | DT_SINGLELINE | DT_NOPREFIX);

  // GDI 只写颜色不写 alpha：把画过的像素标成不透明，其余保持透明。
  auto* pixels = static_cast<unsigned int*>(bits);
  for (int i = 0; i < kSize * kSize; ++i) {
    if ((pixels[i] & 0x00FFFFFFu) != 0) {
      pixels[i] |= 0xFF000000u;
    }
  }

  SelectObject(dc, old_font);
  DeleteObject(font);
  SelectObject(dc, old_pen);
  DeleteObject(pen);
  SelectObject(dc, old_brush);
  DeleteObject(brush);
  SelectObject(dc, old_bitmap);
  DeleteDC(dc);
  ReleaseDC(nullptr, screen);

  HBITMAP mask = CreateBitmap(kSize, kSize, 1, 1, nullptr);
  ICONINFO icon_info = {};
  icon_info.fIcon = TRUE;
  icon_info.hbmMask = mask;
  icon_info.hbmColor = color;
  HICON icon = CreateIconIndirect(&icon_info);
  DeleteObject(mask);
  DeleteObject(color);
  return icon;
}

void ApplyTaskbarUnreadCount(HWND window, int count, const std::wstring& description) {
  ITaskbarList3* taskbar = GetTaskbar();
  if (taskbar == nullptr || window == nullptr) {
    return;
  }
  if (count <= 0) {
    taskbar->SetOverlayIcon(window, nullptr, L"");
    if (g_unread_overlay_icon != nullptr) {
      DestroyIcon(g_unread_overlay_icon);
      g_unread_overlay_icon = nullptr;
    }
    return;
  }
  HICON icon = CreateUnreadOverlayIcon(count);
  if (icon == nullptr) {
    return;
  }
  taskbar->SetOverlayIcon(window, icon, description.c_str());
  if (g_unread_overlay_icon != nullptr) {
    DestroyIcon(g_unread_overlay_icon);
  }
  g_unread_overlay_icon = icon;
}

void ReleaseTaskbarResources() {
  if (g_unread_overlay_icon != nullptr) {
    DestroyIcon(g_unread_overlay_icon);
    g_unread_overlay_icon = nullptr;
  }
  if (g_taskbar != nullptr) {
    g_taskbar->Release();
    g_taskbar = nullptr;
  }
}

}  // namespace

FlutterWindow::FlutterWindow(const flutter::DartProject& project)
    : project_(project) {}

FlutterWindow::~FlutterWindow() {}

bool FlutterWindow::OnCreate() {
  if (!Win32Window::OnCreate()) {
    return false;
  }

  RECT frame = GetClientArea();

  // The size here must match the window dimensions to avoid unnecessary surface
  // creation / destruction in the startup path.
  flutter_controller_ = std::make_unique<flutter::FlutterViewController>(
      frame.right - frame.left, frame.bottom - frame.top, project_);
  // Ensure that basic setup of the controller was successful.
  if (!flutter_controller_->engine() || !flutter_controller_->view()) {
    return false;
  }
  RegisterPlugins(flutter_controller_->engine());

  // 应用级通道（对齐 macOS 端 MainFlutterWindow 的实现）：
  // 托盘菜单"退出"和单实例检查命中的第二进程都调 terminateApp 显式结束进程。
  // 不能用 dart:io 的 exit()：引擎线程存在时 CRT 清理会死锁，进程退不掉，
  // 必须走 TerminateProcess 强杀。
  app_channel_ =
      std::make_unique<flutter::MethodChannel<flutter::EncodableValue>>(
          flutter_controller_->engine()->messenger(), "wflanchat/app",
          &flutter::StandardMethodCodec::GetInstance());
  app_channel_->SetMethodCallHandler(
      [this](const flutter::MethodCall<flutter::EncodableValue>& call,
             std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>>
                 result) {
        const std::string& method = call.method_name();
        if (method == "terminateApp") {
          TerminateProcess(GetCurrentProcess(), 0);
          return;  // 进程已终止，不会走到
        }
        if (method == "setTaskbarUnreadCount") {
          int count = 0;
          std::wstring description;
          if (const auto* args =
                  std::get_if<flutter::EncodableMap>(call.arguments())) {
            const auto count_it =
                args->find(flutter::EncodableValue("count"));
            if (count_it != args->end()) {
              if (const auto* value = std::get_if<int>(&count_it->second)) {
                count = *value;
              }
            }
            const auto desc_it =
                args->find(flutter::EncodableValue("description"));
            if (desc_it != args->end()) {
              if (const auto* value =
                      std::get_if<std::string>(&desc_it->second)) {
                description = Utf8ToWide(*value);
              }
            }
          }
          ApplyTaskbarUnreadCount(GetHandle(), count, description);
          result->Success(flutter::EncodableValue(true));
          return;
        }
        if (method == "flashTaskbar") {
          FLASHWINFO info = {};
          info.cbSize = sizeof(FLASHWINFO);
          info.hwnd = GetHandle();
          info.dwFlags = FLASHW_TRAY | FLASHW_TIMERNOFG;
          info.uCount = 0;
          info.dwTimeout = 0;
          FlashWindowEx(&info);
          result->Success(flutter::EncodableValue(true));
          return;
        }
        if (method == "stopTaskbarFlash") {
          FLASHWINFO info = {};
          info.cbSize = sizeof(FLASHWINFO);
          info.hwnd = GetHandle();
          info.dwFlags = FLASHW_STOP;
          FlashWindowEx(&info);
          result->Success(flutter::EncodableValue(true));
          return;
        }
        result->NotImplemented();
      });
  // 子窗口（通话/图片预览，desktop_multi_window 独立引擎）注册所需插件。
  // 子窗口引擎不继承主窗口插件表：通话需要 flutter_webrtc，两个子窗口都
  // 用 window_manager。不注册 TrayManagerPlugin：其 Windows 实现把
  // MethodChannel 存在进程级全局变量里，子窗口注册会把主窗口的托盘顶掉。
  DesktopMultiWindowSetWindowCreatedCallback([](void* controller) {
    auto* flutter_view_controller =
        reinterpret_cast<flutter::FlutterViewController*>(controller);
    auto* registry = flutter_view_controller->engine();
    FlutterWebRTCPluginRegisterWithRegistrar(
        registry->GetRegistrarForPlugin("FlutterWebRTCPlugin"));
    WindowManagerPluginRegisterWithRegistrar(
        registry->GetRegistrarForPlugin("WindowManagerPlugin"));
  });
  SetChildContent(flutter_controller_->view()->GetNativeWindow());

  flutter_controller_->engine()->SetNextFrameCallback([&]() {
    this->Show();
  });

  // Flutter can complete the first frame before the "show window" callback is
  // registered. The following call ensures a frame is pending to ensure the
  // window is shown. It is a no-op if the first frame hasn't completed yet.
  flutter_controller_->ForceRedraw();

  return true;
}

void FlutterWindow::OnDestroy() {
  ReleaseTaskbarResources();
  if (flutter_controller_) {
    flutter_controller_ = nullptr;
  }

  Win32Window::OnDestroy();
}

LRESULT
FlutterWindow::MessageHandler(HWND hwnd, UINT const message,
                              WPARAM const wparam,
                              LPARAM const lparam) noexcept {
  // Give Flutter, including plugins, an opportunity to handle window messages.
  if (flutter_controller_) {
    std::optional<LRESULT> result =
        flutter_controller_->HandleTopLevelWindowProc(hwnd, message, wparam,
                                                      lparam);
    if (result) {
      return *result;
    }
  }

  switch (message) {
    case WM_FONTCHANGE:
      flutter_controller_->engine()->ReloadSystemFonts();
      break;
  }

  return Win32Window::MessageHandler(hwnd, message, wparam, lparam);
}
