//
//  Generated file. Do not edit.
//

// clang-format off

#include "generated_plugin_registrant.h"

#include <nitro_vani/nitro_vani_plugin.h>

void fl_register_plugins(FlPluginRegistry* registry) {
  g_autoptr(FlPluginRegistrar) nitro_vani_registrar =
      fl_plugin_registry_get_registrar_for_plugin(registry, "NitroVaniPlugin");
  nitro_vani_plugin_register_with_registrar(nitro_vani_registrar);
}
