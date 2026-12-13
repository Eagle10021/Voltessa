// Registers the Voltessa settings as an entry of the pause menu's Mods tab.
import { lua } from "@/bridge"

const BUTTON = "voltessa"

export async function onLoad() {
  window.bngApi?.engineLua('if not voltessa_traffic then extensions.load("voltessa_traffic") end')
  await lua.extensions.ui_pause_actions.registerModButton({
    id: BUTTON,
    tabId: "mods",
    label: "Voltessa",
    icon: "charge",
    componentName: "/ui/ui-vue/mods/voltessa/VoltessaPage.vue",
  })
}

export async function onUnload() {
  await lua.extensions.ui_pause_actions.unregisterModButton(BUTTON)
}
