#ifndef FLUTTER_PLUGIN_DONGWEN_CORE_PLUGIN_H_
#define FLUTTER_PLUGIN_DONGWEN_CORE_PLUGIN_H_

#include <flutter/method_channel.h>
#include <flutter/plugin_registrar_windows.h>
#include <flutter/texture_registrar.h>

#include <memory>

namespace dongwen_core_plugin {

class DongwenCorePlugin : public flutter::Plugin {
 public:
  static void RegisterWithRegistrar(flutter::PluginRegistrarWindows* registrar);

  explicit DongwenCorePlugin(flutter::TextureRegistrar* texture_registrar);
  ~DongwenCorePlugin() override;

  DongwenCorePlugin(const DongwenCorePlugin&) = delete;
  DongwenCorePlugin& operator=(const DongwenCorePlugin&) = delete;

 private:
  void HandleMethodCall(
      const flutter::MethodCall<flutter::EncodableValue>& method_call,
      std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>> result);

  class Impl;
  std::unique_ptr<Impl> impl_;
};

}  // namespace dongwen_core_plugin

#endif  // FLUTTER_PLUGIN_DONGWEN_CORE_PLUGIN_H_
