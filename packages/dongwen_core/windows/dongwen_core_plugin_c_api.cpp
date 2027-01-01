#include "include/dongwen_core/dongwen_core_plugin_c_api.h"

#include <flutter/plugin_registrar_windows.h>

#include "dongwen_core_plugin.h"

void DongwenCorePluginCApiRegisterWithRegistrar(
    FlutterDesktopPluginRegistrarRef registrar) {
  dongwen_core_plugin::DongwenCorePlugin::RegisterWithRegistrar(
      flutter::PluginRegistrarManager::GetInstance()
          ->GetRegistrar<flutter::PluginRegistrarWindows>(registrar));
}
