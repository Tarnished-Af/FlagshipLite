package com.android.systemui.samsung.quicksetting.ui.base.visibility;

import android.os.Handler;
import android.os.Looper;
import android.os.SystemClock;
import androidx.compose.runtime.MutableState;
import androidx.compose.ui.geometry.Rect;
import androidx.compose.ui.layout.LayoutCoordinates;
import androidx.compose.ui.layout.LayoutCoordinatesKt;
import java.lang.reflect.Method;
import kotlin.Unit;
import kotlin.jvm.functions.Function1;

/**
 * Clean-room shadow of VisibleRatioKt$$ExternalSyntheticLambda1 (used by QuickTileBox
 * AnimatableTileBoxItem onGloballyPositioned). Throttles mid-swipe ratio recomputations
 * to 100 ms with a 120 ms settle flush, avoids intermediate Rect allocations, and
 * deduplicates MutableState writes within 0.005f.
 *
 * Stock callers invoke Object.<init>() directly and populate f$0 via iput-object,
 * so all instance fields intentionally rely on JVM default zero/false/null values.
 */
public final class VisibleRatioKt$$ExternalSyntheticLambda1 implements Function1 {
    private static final long THROTTLE_MS = 100L;
    private static final long SETTLE_DELAY_MS = 120L;
    private static final float RATIO_EPSILON = 0.005f;
    private static final Handler MAIN_HANDLER = createMainHandler();
    private static final Method GET_SIZE_METHOD = findGetSizeMethod();

    public MutableState f$0;

    private long lastRunMs;
    private float lastRatio;
    private boolean hasValue;
    private LayoutCoordinates pendingCoords;
    private Runnable flushRunnable;

    private static Handler createMainHandler() {
        Looper looper = Looper.getMainLooper();
        return looper != null ? new Handler(looper) : null;
    }

    private static Method findGetSizeMethod() {
        try {
            return LayoutCoordinates.class.getMethod("getSize-YbymL2g");
        } catch (ReflectiveOperationException ignored) {
            return null;
        }
    }

    @Override
    public final Object invoke(Object arg) {
        LayoutCoordinates coords = (LayoutCoordinates) arg;
        if (coords == null) {
            return Unit.INSTANCE;
        }

        long now = SystemClock.uptimeMillis();
        if (!hasValue || (now - lastRunMs) >= THROTTLE_MS) {
            pendingCoords = null;
            if (MAIN_HANDLER != null && flushRunnable != null) {
                MAIN_HANDLER.removeCallbacks(flushRunnable);
            }
            lastRunMs = now;
            computeAndApply(coords);
            return Unit.INSTANCE;
        }

        pendingCoords = coords;
        if (MAIN_HANDLER != null) {
            if (flushRunnable == null) {
                flushRunnable = new Runnable() {
                    @Override
                    public void run() {
                        flushPending();
                    }
                };
            }
            MAIN_HANDLER.removeCallbacks(flushRunnable);
            MAIN_HANDLER.postDelayed(flushRunnable, SETTLE_DELAY_MS);
        }
        return Unit.INSTANCE;
    }

    private void flushPending() {
        LayoutCoordinates coords = pendingCoords;
        pendingCoords = null;
        if (coords == null) {
            return;
        }
        lastRunMs = SystemClock.uptimeMillis();
        try {
            computeAndApply(coords);
        } catch (IllegalStateException ignored) {
        }
    }

    @SuppressWarnings("unchecked")
    private void computeAndApply(LayoutCoordinates coords) {
        MutableState state = this.f$0;
        if (state == null) {
            return;
        }

        float ratio = 1.0f;
        LayoutCoordinates parent = coords.getParentCoordinates();
        if (parent != null && GET_SIZE_METHOD != null) {
            try {
                Object boxed = GET_SIZE_METHOD.invoke(parent);
                if (boxed instanceof Long) {
                    long packed = ((Long) boxed).longValue();
                    float parentH = (float) ((int) (packed & 0xFFFFFFFFL));
                    Rect item = LayoutCoordinatesKt.boundsInParent(coords);
                    if (item != null) {
                        ratio = computeVisibleRatio(item.top, item.bottom, 0f, parentH);
                    }
                }
            } catch (ReflectiveOperationException ignored) {
                ratio = 1.0f;
            }
        }

        if (!hasValue || Math.abs(ratio - lastRatio) > RATIO_EPSILON) {
            hasValue = true;
            lastRatio = ratio;
            state.setValue(Float.valueOf(ratio));
        }
    }

    private static float computeVisibleRatio(float top, float bottom, float cTop, float cBottom) {
        float itemH = bottom - top;
        if (itemH <= 0f) {
            return 1.0f;
        }
        float overlap = Math.min(bottom, cBottom) - Math.max(top, cTop);
        if (overlap < 0f) {
            overlap = 0f;
        }
        float ratio = (overlap / itemH) + 0.1f;
        if (ratio < 0f) {
            return 0f;
        }
        if (ratio > 1.0f) {
            return 1.0f;
        }
        return ratio;
    }
}
