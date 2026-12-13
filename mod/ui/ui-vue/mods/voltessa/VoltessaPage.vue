<template>
  <!-- Share of hybrid and electric vehicles in traffic. Lua side: lua/ge/extensions/voltessa/traffic.lua. -->
  <div class="voltessa-page">
    <BngCardHeading>Voltessa</BngCardHeading>
    <BngRow>
      <template #label>Hybrid and electric traffic, %</template>
      <BngSlider :emit-while-dragging="true" :debounce="0" :min="0" :max="Math.round(state.maxShare * 100)" :step="5" :with-input="true"
                 :modelValue="Math.round(state.share * 100)" @update:modelValue="set" />
    </BngRow>
    <div class="voltessa-note">
      Used the next time traffic is spawned. These are fully detailed cars, so a high share costs frames.
    </div>
  </div>
</template>

<script setup>
import { onMounted, ref } from "vue"
import { BngSlider, BngRow, BngCardHeading } from "@/common/components/base"

const state = ref({ share: 0.25, maxShare: 0.4 })

// loads the game side if nothing has yet, or replaces an older running copy of it
const VERSION = 1
const STATE = `(function()
  if not voltessa_traffic then
    extensions.load("voltessa_traffic")
  elseif voltessa_traffic.VERSION ~= ${VERSION} then
    extensions.reload("voltessa_traffic")
  end
  return voltessa_traffic and voltessa_traffic.uiState() or nil
end)()`

function apply(result) {
  if (result && typeof result === "object") state.value = result
}

function set(percent) {
  const share = Number(percent) / 100
  if (!Number.isFinite(share) || share === state.value.share) return
  state.value.share = share
  window.bngApi?.engineLua(`voltessa_traffic and voltessa_traffic.uiSet(${share}) or nil`, apply)
}

onMounted(() => window.bngApi?.engineLua(STATE, apply))
</script>

<style scoped lang="scss">
.voltessa-page {
  display: flex;
  flex-direction: column;
  gap: 0.25em;
  padding: 0.5em 0.75em 1em;
}

.voltessa-note {
  font-size: 0.9em;
  color: var(--bng-cool-gray-300, #bbb);
  padding: 0.2em 0.25em 0.5em;
}
</style>
