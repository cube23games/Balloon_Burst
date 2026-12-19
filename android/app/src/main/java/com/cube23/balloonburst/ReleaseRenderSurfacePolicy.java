package com.cube23.balloonburst;

/** Pure selection policy, independent of Android and Flutter lifecycle.
 * Only the exact hardware identity and OS tested in B16/B17 are eligible.
 */
public final class ReleaseRenderSurfacePolicy {
    private ReleaseRenderSurfacePolicy() {}

    public enum Selection {
        QA_TEXTURE, VALIDATED_MOTOROLA_TEXTURE, FLUTTER_DEFAULT;

        public boolean useTexture() {
            return this != FLUTTER_DEFAULT;
        }
    }

    public static Selection select(boolean qaTexture, boolean releaseEnabled,
                                   String manufacturer, String model, int sdk) {
        if (qaTexture) return Selection.QA_TEXTURE;
        if (releaseEnabled && sdk == 36
                && "motorola".equalsIgnoreCase(manufacturer)
                && "moto g - 2026".equalsIgnoreCase(model)) {
            return Selection.VALIDATED_MOTOROLA_TEXTURE;
        }
        return Selection.FLUTTER_DEFAULT;
    }
}
