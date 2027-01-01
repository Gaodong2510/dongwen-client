//
//  Generated file. Do not edit.
//

// clang-format off

#include "generated_plugin_registrant.h"

#include <dongwen_core/dongwen_core_plugin_c_api.h>
#include <fvp/fvp_plugin_c_api.h>
#include <media_kit_hdr_libs_windows/media_kit_hdr_libs_windows_plugin_c_api.h>
#include <url_launcher_windows/url_launcher_windows.h>
#include <media_kit_hdr/media_kit_hdr_plugin_c_api.h>
#include <media_kit_video/media_kit_video_plugin_c_api.h>

void RegisterPlugins(flutter::PluginRegistry* registry) {
  DongwenCorePluginCApiRegisterWithRegistrar(
      registry->GetRegistrarForPlugin("DongwenCorePluginCApi"));
  FvpPluginCApiRegisterWithRegistrar(
      registry->GetRegistrarForPlugin("FvpPluginCApi"));
  MediaKitHdrLibsWindowsPluginCApiRegisterWithRegistrar(
      registry->GetRegistrarForPlugin("MediaKitHdrLibsWindowsPluginCApi"));
  UrlLauncherWindowsRegisterWithRegistrar(
      registry->GetRegistrarForPlugin("UrlLauncherWindows"));
  MediaKitHdrPluginCApiRegisterWithRegistrar(
      registry->GetRegistrarForPlugin("MediaKitHdrPluginCApi"));
  MediaKitVideoPluginCApiRegisterWithRegistrar(
      registry->GetRegistrarForPlugin("MediaKitVideoPluginCApi"));
}
