import com.cube23.balloonburst.ReleaseRenderSurfacePolicy;
import com.cube23.balloonburst.ReleaseRenderSurfacePolicy.Selection;

public final class ReleaseRenderSurfacePolicyTest {
    private static int checks = 0;

    private static void check(boolean qa, boolean enabled, String make,
                              String model, int sdk, Selection expected) {
        Selection actual = ReleaseRenderSurfacePolicy.select(qa, enabled, make, model, sdk);
        if (actual != expected || actual.useTexture() != (expected != Selection.FLUTTER_DEFAULT)) {
            throw new AssertionError("Expected " + expected + ", got " + actual);
        }
        checks++;
    }

    public static void main(String[] args) {
        check(false, true, "motorola", "moto g - 2026", 36, Selection.VALIDATED_MOTOROLA_TEXTURE);
        check(false, true, "Motorola", "Moto G - 2026", 36, Selection.VALIDATED_MOTOROLA_TEXTURE);
        check(false, false, "motorola", "moto g - 2026", 36, Selection.FLUTTER_DEFAULT);
        check(false, true, "motorola", "moto g - 2025", 36, Selection.FLUTTER_DEFAULT);
        check(false, true, "motorola", "moto g - 2026", 35, Selection.FLUTTER_DEFAULT);
        check(false, true, "motorola", "moto g - 2026", 37, Selection.FLUTTER_DEFAULT);
        check(false, true, "samsung", "moto g - 2026", 36, Selection.FLUTTER_DEFAULT);
        check(false, true, null, "moto g - 2026", 36, Selection.FLUTTER_DEFAULT);
        check(false, true, "motorola", null, 36, Selection.FLUTTER_DEFAULT);
        check(false, true, "motorola", "moto g - 2026 plus", 36, Selection.FLUTTER_DEFAULT);
        check(true, false, "samsung", "other", 35, Selection.QA_TEXTURE);
        check(true, true, "motorola", "moto g - 2026", 36, Selection.QA_TEXTURE);
        check(true, false, null, null, 0, Selection.QA_TEXTURE);
        System.out.println("PASS: release render surface policy " + checks + " cases");
    }
}
