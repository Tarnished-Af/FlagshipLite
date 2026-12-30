package androidx.compose.ui.platform;

import android.view.View;
import java.lang.ref.WeakReference;
import java.util.WeakHashMap;

public final class Api35Impl {
    private static final WeakHashMap<View, Float> LAST = new WeakHashMap<>();
    private static WeakReference<View> lastView;
    private static float lastRate = Float.NaN;

    private Api35Impl() {}

    public static void setRequestedFrameRate(View view, float frameRate) {
        if (view == null) return;
        WeakReference<View> ref = lastView;
        if (ref != null && ref.get() == view && Float.compare(lastRate, frameRate) == 0) {
            return;
        }
        Float prev = LAST.get(view);
        if (prev != null && Float.compare(prev.floatValue(), frameRate) == 0) {
            lastView = new WeakReference<>(view);
            lastRate = frameRate;
            return;
        }
        LAST.put(view, Float.valueOf(frameRate));
        lastView = new WeakReference<>(view);
        lastRate = frameRate;
        view.setRequestedFrameRate(frameRate);
    }
}
