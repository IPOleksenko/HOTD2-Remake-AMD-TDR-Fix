using BepInEx;
using BepInEx.Logging;
using HarmonyLib;
using UnityEngine;

namespace Hotd2ShaderWarmupFix
{
    /// <summary>
    /// Prevents AMD GPU driver timeout (TDR / LiveKernelEvent 141 / DXGI 0x887A0005)
    /// triggered by ShaderVariantCollection.WarmUpProgressively / WarmUp in HDRP.
    /// Unity compiles needed shader variants lazily on demand into AMD DxCache instead.
    /// </summary>
    [BepInPlugin("fix.hotd2.shaderwarmup.tdr", "HOTD2 Remake AMD TDR Fix", "1.0.0")]
    public class Plugin : BaseUnityPlugin
    {
        internal static ManualLogSource Log;

        private void Awake()
        {
            Log = Logger;
            var harmony = new Harmony("fix.hotd2.shaderwarmup.tdr");
            harmony.PatchAll(typeof(Hooks));
            Log.LogInfo("Loaded HOTD2 Remake AMD TDR Fix (skipping shader collection warmup).");
        }

        private static class Hooks
        {
            [HarmonyPatch(typeof(ShaderVariantCollection), "WarmUp")]
            [HarmonyPrefix]
            private static bool SkipCollectionWarmUp(ShaderVariantCollection __instance)
            {
                string name = __instance != null ? __instance.name : "<null>";
                int count = __instance != null ? __instance.variantCount : 0;
                Log.LogInfo("Skipped ShaderVariantCollection.WarmUp(" + name + ", variants=" + count + ").");
                return false;
            }

            [HarmonyPatch(typeof(ShaderVariantCollection), "WarmUpProgressively")]
            [HarmonyPrefix]
            private static bool SkipCollectionWarmUpProgressively(ShaderVariantCollection __instance, int variantCount, ref bool __result)
            {
                string name = __instance != null ? __instance.name : "<null>";
                int total = __instance != null ? __instance.variantCount : 0;
                Log.LogInfo("Skipped ShaderVariantCollection.WarmUpProgressively(" + name + ", step=" + variantCount + ", variants=" + total + ").");
                __result = true;
                return false;
            }

            [HarmonyPatch(typeof(Shader), "WarmupAllShaders")]
            [HarmonyPrefix]
            private static bool SkipWarmupAllShaders()
            {
                Log.LogInfo("Skipped Shader.WarmupAllShaders().");
                return false;
            }
        }
    }
}
