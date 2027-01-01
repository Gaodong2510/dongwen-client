// Windows native plugin registrant — runs exclusively on Dongwen Core v2
// (intentionally excludes legacy fvp / media_kit / media_kit_hdr third-party playback plugins).

#include "flutter/generated_plugin_registrant.h"

#include <dongwen_core/dongwen_core_plugin_c_api.h>
#include <url_launcher_windows/url_launcher_windows.h>

void RegisterPlugins(flutter::PluginRegistry* registry) {
  DongwenCorePluginCApiRegisterWithRegistrar(
      registry->GetRegistrarForPlugin("DongwenCorePluginCApi"));
  UrlLauncherWindowsRegisterWithRegistrar(
      registry->GetRegistrarForPlugin("UrlLauncherWindows"));
}
