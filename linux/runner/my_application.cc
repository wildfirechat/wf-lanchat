#include "my_application.h"

#include <flutter_linux/flutter_linux.h>
#ifdef GDK_WINDOWING_X11
#include <gdk/gdkx.h>
#endif

#include "flutter/generated_plugin_registrant.h"

#include <stdlib.h>

#include <desktop_multi_window/desktop_multi_window_plugin.h>
#include <flutter_webrtc/flutter_web_r_t_c_plugin.h>
#include <window_manager/window_manager_plugin.h>

#ifdef GDK_WINDOWING_X11
#include <X11/Xlib.h>

// GLX 协议里 glXMakeCurrent / glXMakeContextCurrent 的 minor opcode。
static const int kGlxMakeCurrentOpcode = 5;
static const int kGlxMakeContextCurrentOpcode = 26;

static int (*_defaultXErrorHandler)(Display*, XErrorEvent*) = nullptr;
static int _glxMajorOpcode = -1;

// GDK 自带的 X 错误处理器对任何未被 trap 的 X error 都会 exit(1)。
// desktop_multi_window 的每个子窗口是独立引擎、各有 GL context：窗口销毁
// 走的 unrealize 路径没有平台/光栅线程同步，引擎还活着时光栅线程可能正
// 持有同一个 context，再 make current 服务端回 BadAccess，整个进程就没了。
// 这一帧本来就是要丢弃的（窗口正在销毁），只吞掉 GLX make-current 这一类
// 错误，其余 X 错误仍交回 GDK 原处理器。（抄自 flutter-chat 同名实现）
static int _onXError(Display* xdisplay, XErrorEvent* error) {
  if (_glxMajorOpcode > 0 && error->request_code == _glxMajorOpcode &&
      (error->minor_code == kGlxMakeContextCurrentOpcode ||
       error->minor_code == kGlxMakeCurrentOpcode)) {
    static volatile gint ignored_count = 0;
    gint count = g_atomic_int_add(&ignored_count, 1) + 1;
    if (count <= 5 || count % 100 == 0) {
      g_warning(
          "忽略 GLX make-current 错误(第 %d 次,error_code=%d minor_code=%d "
          "serial=%lu):窗口销毁与光栅线程抢同一个 GL context,该帧作废,"
          "进程继续运行。",
          count, error->error_code, error->minor_code, error->serial);
    }
    return 0;
  }
  return _defaultXErrorHandler != nullptr
             ? _defaultXErrorHandler(xdisplay, error)
             : 0;
}

static void _installXErrorHandler() {
  static gboolean installed = FALSE;
  if (installed) {
    return;
  }
  GdkDisplay* display = gdk_display_get_default();
  if (display == nullptr || !GDK_IS_X11_DISPLAY(display)) {
    return;  // Wayland 下没有这条路径
  }
  Display* xdisplay = GDK_DISPLAY_XDISPLAY(display);
  int first_event = 0;
  int first_error = 0;
  if (!XQueryExtension(xdisplay, "GLX", &_glxMajorOpcode, &first_event,
                       &first_error)) {
    _glxMajorOpcode = -1;
  }
  _defaultXErrorHandler = XSetErrorHandler(_onXError);
  installed = TRUE;
}
#endif  // GDK_WINDOWING_X11

// 应用图标。
//
// Flutter 的 Linux 模板不设窗口图标，窗口和任务栏只会显示系统默认的占位
// 图标。图标由 CMake 装在 bundle 的 share/icons 下（标准 hicolor 目录树，
// 文件名就是 APPLICATION_ID），这里把各尺寸 PNG 设为默认窗口图标。
// 默认图标是进程级的，desktop_multi_window 开的子窗口会自动继承。
//（精简自 flutter-chat 同名实现：另加 icon theme 搜索路径，供菜单/托盘
// 按 icon-name 取图）
static gchar* _applicationIconRoot() {
  g_autofree gchar* exe_path = g_file_read_link("/proc/self/exe", nullptr);
  if (exe_path == nullptr) {
    return nullptr;
  }
  g_autofree gchar* exe_dir = g_path_get_dirname(exe_path);
  return g_build_filename(exe_dir, "share", "icons", nullptr);
}

static GList* _loadApplicationIcons(const gchar* icon_root) {
  static const int kIconSizes[] = {16, 24, 32, 48, 64, 128, 256, 512};
  g_autofree gchar* icon_file_name =
      g_strdup_printf("%s.png", APPLICATION_ID);
  GList* icons = nullptr;
  for (gsize i = 0; i < G_N_ELEMENTS(kIconSizes); i++) {
    g_autofree gchar* size_dir =
        g_strdup_printf("%dx%d", kIconSizes[i], kIconSizes[i]);
    g_autofree gchar* icon_path = g_build_filename(
        icon_root, "hicolor", size_dir, "apps", icon_file_name, nullptr);
    GdkPixbuf* pixbuf = gdk_pixbuf_new_from_file(icon_path, nullptr);
    if (pixbuf != nullptr) {
      // 用 append 保持由大到小的顺序，窗口管理器通常优先使用第一个尺寸。
      icons = g_list_append(icons, pixbuf);
    }
  }
  return icons;
}

static void _installApplicationIcon(GtkWindow* window) {
  static gboolean installed = FALSE;

  g_autofree gchar* icon_root = _applicationIconRoot();
  if (icon_root == nullptr) {
    return;
  }

  GtkIconTheme* icon_theme = gtk_icon_theme_get_default();
  gtk_icon_theme_append_search_path(icon_theme, icon_root);

  if (!installed) {
    installed = TRUE;
    GList* icons = _loadApplicationIcons(icon_root);
    if (icons == nullptr) {
      g_warning("未找到应用图标(%s/hicolor/*/apps/%s.png)，窗口将使用系统默认图标。",
                icon_root, APPLICATION_ID);
      return;
    }
    gtk_window_set_default_icon_list(icons);
    g_list_free_full(icons, g_object_unref);
  }

  if (window != nullptr) {
    // 优先用图标主题里的名字：桌面环境（GNOME/KDE 任务栏、Wayland  compositor）
    // 通常靠 icon-name / .desktop 匹配，显式设置名字比只设 pixbuf 列表更可靠。
    gtk_window_set_icon_name(window, APPLICATION_ID);

    // 兜底：再显式加载 PNG 列表设到窗口上，确保 X11 下的 _NET_WM_ICON
    // 和标题栏图标一定带应用图标而不是系统默认占位图。
    GList* icons = _loadApplicationIcons(icon_root);
    if (icons != nullptr) {
      gtk_window_set_icon_list(window, icons);
      g_list_free_full(icons, g_object_unref);
    }
  }
}

struct _MyApplication {
  GtkApplication parent_instance;
  char** dart_entrypoint_arguments;
};

G_DEFINE_TYPE(MyApplication, my_application, GTK_TYPE_APPLICATION)

// 主窗口句柄，供原生通道方法（显示窗口、结束进程）使用。
static GtkWindow* g_main_window = nullptr;

// Called when first Flutter frame received.
static void first_frame_cb(MyApplication* self, FlView *view)
{
  gtk_widget_show(gtk_widget_get_toplevel(GTK_WIDGET(view)));
}

// 应用级通道 wflanchat/app 的方法处理（对齐 macOS 端 MainFlutterWindow 的
// 实现）：托盘菜单"退出"和单实例检查命中的第二进程都调 terminateApp
// 显式结束进程；托盘"显示窗口"调 showMainWindow 从 iconify 状态恢复。
static void app_channel_method_call_cb(FlMethodChannel* channel,
                                       FlMethodCall* method_call,
                                       gpointer user_data) {
  const gchar* method = fl_method_call_get_name(method_call);
  if (g_strcmp0(method, "terminateApp") == 0) {
    fl_method_call_respond_success(method_call, nullptr, nullptr);
    exit(0);
  }
  if (g_strcmp0(method, "showMainWindow") == 0) {
    if (g_main_window != nullptr) {
      gtk_window_set_skip_taskbar_hint(g_main_window, FALSE);
      gtk_window_deiconify(g_main_window);
      gtk_window_present(g_main_window);
    }
    fl_method_call_respond_success(method_call, nullptr, nullptr);
    return;
  }
  if (g_strcmp0(method, "setTaskbarUrgency") == 0) {
    // 新消息到达且窗口不在前台：让任务栏条目闪烁/高亮（X11 的 urgency
    // hint）。回到前台后调用方会再传 urgent=false 取消。
    gboolean urgent = FALSE;
    FlValue* args = fl_method_call_get_args(method_call);
    if (args != nullptr && fl_value_get_type(args) == FL_VALUE_TYPE_MAP) {
      FlValue* value = fl_value_lookup_string(args, "urgent");
      if (value != nullptr && fl_value_get_type(value) == FL_VALUE_TYPE_BOOL) {
        urgent = fl_value_get_bool(value);
      }
    }
    if (g_main_window != nullptr) {
      gtk_window_set_urgency_hint(g_main_window, urgent);
    }
    fl_method_call_respond_success(method_call, nullptr, nullptr);
    return;
  }
  fl_method_call_respond_not_implemented(method_call, nullptr);
}

// 主窗口关闭按钮：在 Linux 上直接最小化到托盘，不销毁窗口。
// window_manager 的 setPreventClose 在当前 Flutter 3.44 + Linux 组合下没有正确生效，
// 这里用原生 delete-event 兜底拦截，避免触发 FlutterEngineRemoveView 崩溃。
static gboolean on_main_window_delete_event(GtkWidget* widget,
                                            GdkEvent* event,
                                            gpointer user_data) {
  // 最小化并隐藏任务栏图标，实现 Linux 下的 close-to-tray。
  gtk_window_set_skip_taskbar_hint(GTK_WINDOW(widget), TRUE);
  gtk_window_iconify(GTK_WINDOW(widget));
  g_signal_stop_emission_by_name(widget, "delete-event");
  return TRUE;
}

// Implements GApplication::activate.
static void my_application_activate(GApplication* application) {
  MyApplication* self = MY_APPLICATION(application);

  GtkWindow* window =
      GTK_WINDOW(gtk_application_window_new(GTK_APPLICATION(application)));
  g_main_window = window;

  // 进程级默认窗口图标（bundle/share/icons 下的 hicolor 树），
  // 主窗口和 desktop_multi_window 子窗口都继承。
  // 必须在 window 创建后调用，才能显式给主窗口设图标。
  _installApplicationIcon(window);

  // 原生层拦截关闭按钮：最小化到托盘，禁止 GTK 销毁主窗口。
  g_signal_connect(window, "delete-event",
                   G_CALLBACK(on_main_window_delete_event), nullptr);

  // Use a header bar when running in GNOME as this is the common style used
  // by applications and is the setup most users will be using (e.g. Ubuntu
  // desktop).
  // If running on X and not using GNOME then just use a traditional title bar
  // in case the window manager does more exotic layout, e.g. tiling.
  // If running on Wayland assume the header bar will work (may need changing
  // if future cases occur).
  gboolean use_header_bar = TRUE;
#ifdef GDK_WINDOWING_X11
  GdkScreen* screen = gtk_window_get_screen(window);
  if (GDK_IS_X11_SCREEN(screen)) {
    const gchar* wm_name = gdk_x11_screen_get_window_manager_name(screen);
    if (g_strcmp0(wm_name, "GNOME Shell") != 0) {
      use_header_bar = FALSE;
    }
  }
#endif
  if (use_header_bar) {
    GtkHeaderBar* header_bar = GTK_HEADER_BAR(gtk_header_bar_new());
    gtk_widget_show(GTK_WIDGET(header_bar));
    gtk_header_bar_set_title(header_bar, "WFLanChat");
    gtk_header_bar_set_show_close_button(header_bar, TRUE);
    gtk_window_set_titlebar(window, GTK_WIDGET(header_bar));
  } else {
    gtk_window_set_title(window, "WFLanChat");
  }

  gtk_window_set_default_size(window, 1280, 720);

  g_autoptr(FlDartProject) project = fl_dart_project_new();
  fl_dart_project_set_dart_entrypoint_arguments(project, self->dart_entrypoint_arguments);

  FlView* view = fl_view_new(project);
  GdkRGBA background_color;
  // Background defaults to black, override it here if necessary, e.g. #00000000 for transparent.
  gdk_rgba_parse(&background_color, "#000000");
  fl_view_set_background_color(view, &background_color);
  gtk_widget_show(GTK_WIDGET(view));
  gtk_container_add(GTK_CONTAINER(window), GTK_WIDGET(view));

  // Show the window when Flutter renders.
  // Requires the view to be realized so we can start rendering.
  g_signal_connect_swapped(view, "first-frame", G_CALLBACK(first_frame_cb), self);
  gtk_widget_realize(GTK_WIDGET(view));

  fl_register_plugins(FL_PLUGIN_REGISTRY(view));

  // 应用级通道（wflanchat/app）。channel 生命周期与进程一致，有意不 unref。
  FlMethodChannel* app_channel = fl_method_channel_new(
      fl_engine_get_binary_messenger(fl_view_get_engine(view)),
      "wflanchat/app", FL_METHOD_CODEC(fl_standard_method_codec_new()));
  fl_method_channel_set_method_call_handler(
      app_channel, app_channel_method_call_cb, nullptr, nullptr);

#ifdef GDK_WINDOWING_X11
  _installXErrorHandler();
#endif

  // 子窗口（通话/图片预览，desktop_multi_window 独立引擎）注册所需插件。
  // 子窗口引擎不继承主窗口插件表：通话需要 flutter_webrtc，两个子窗口都
  // 用 window_manager。不注册 tray_manager：其 Linux 实现用进程级全局
  // 记录最后注册的插件对象，子窗口注册会顶掉，子窗口关闭后点托盘菜单即崩。
  desktop_multi_window_plugin_set_window_created_callback([](FlPluginRegistry* registry){
    g_autoptr(FlPluginRegistrar) flutter_webrtc_registrar =
        fl_plugin_registry_get_registrar_for_plugin(registry, "FlutterWebRTCPlugin");
    flutter_web_r_t_c_plugin_register_with_registrar(flutter_webrtc_registrar);
    g_autoptr(FlPluginRegistrar) window_manager_registrar =
        fl_plugin_registry_get_registrar_for_plugin(registry, "WindowManagerPlugin");
    window_manager_plugin_register_with_registrar(window_manager_registrar);
  });

  gtk_widget_grab_focus(GTK_WIDGET(view));
}

// Implements GApplication::local_command_line.
static gboolean my_application_local_command_line(GApplication* application, gchar*** arguments, int* exit_status) {
  MyApplication* self = MY_APPLICATION(application);
  // Strip out the first argument as it is the binary name.
  self->dart_entrypoint_arguments = g_strdupv(*arguments + 1);

  g_autoptr(GError) error = nullptr;
  if (!g_application_register(application, nullptr, &error)) {
     g_warning("Failed to register: %s", error->message);
     *exit_status = 1;
     return TRUE;
  }

  g_application_activate(application);
  *exit_status = 0;

  return TRUE;
}

// Implements GApplication::startup.
static void my_application_startup(GApplication* application) {
  //MyApplication* self = MY_APPLICATION(object);

  // Perform any actions required at application startup.

  G_APPLICATION_CLASS(my_application_parent_class)->startup(application);
}

// Implements GApplication::shutdown.
static void my_application_shutdown(GApplication* application) {
  //MyApplication* self = MY_APPLICATION(object);

  // Perform any actions required at application shutdown.

  G_APPLICATION_CLASS(my_application_parent_class)->shutdown(application);
}

// Implements GObject::dispose.
static void my_application_dispose(GObject* object) {
  MyApplication* self = MY_APPLICATION(object);
  g_clear_pointer(&self->dart_entrypoint_arguments, g_strfreev);
  G_OBJECT_CLASS(my_application_parent_class)->dispose(object);
}

static void my_application_class_init(MyApplicationClass* klass) {
  G_APPLICATION_CLASS(klass)->activate = my_application_activate;
  G_APPLICATION_CLASS(klass)->local_command_line = my_application_local_command_line;
  G_APPLICATION_CLASS(klass)->startup = my_application_startup;
  G_APPLICATION_CLASS(klass)->shutdown = my_application_shutdown;
  G_OBJECT_CLASS(klass)->dispose = my_application_dispose;
}

static void my_application_init(MyApplication* self) {}

MyApplication* my_application_new() {
  // Set the program name to the application ID, which helps various systems
  // like GTK and desktop environments map this running application to its
  // corresponding .desktop file. This ensures better integration by allowing
  // the application to be recognized beyond its binary name.
  g_set_prgname(APPLICATION_ID);

  return MY_APPLICATION(g_object_new(my_application_get_type(),
                                     "application-id", APPLICATION_ID,
                                     "flags", G_APPLICATION_NON_UNIQUE,
                                     nullptr));
}
