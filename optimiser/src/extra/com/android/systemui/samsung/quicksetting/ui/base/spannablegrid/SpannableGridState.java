package com.android.systemui.samsung.quicksetting.ui.base.spannablegrid;

import android.os.Handler;
import android.os.Looper;
import androidx.compose.runtime.MutableState;
import androidx.compose.runtime.SnapshotMutationPolicy;
import androidx.compose.runtime.SnapshotStateKt;
import androidx.compose.ui.geometry.Offset;
import androidx.compose.ui.geometry.Rect;
import java.lang.reflect.Method;

/**
 * Clean-room shadow of SpannableGridState that prevents per-frame recomposition
 * of QuickSettingTilePanel and VolumeBar during quick-panel swipe translations.
 *
 * When the root graphicsLayer translates Y/X on every swipe frame, onGloballyPositioned
 * writes a shifted Rect into boundsInWindow even though the panel's size is unchanged.
 * This policy emits immediately on initial layout, size changes, or edit-mode dragging,
 * ignores closed off-screen (-5000px) frames, and debounces position-only swipe shifts
 * until the panel settles so VolumeBar visibility stays accurate with zero mid-swipe
 * recompositions.
 */
public final class SpannableGridState {
    private static final long SETTLE_DELAY_MS = 120L;
    private static final float SIZE_EPSILON = 0.5f;
    private static final float OFF_SCREEN_TOP = -1000f;
    private static final Object ZERO_OFFSET = createZeroOffset();

    public final MutableState boundsInWindow$delegate;
    public final MutableState draggingOffset$delegate;
    public final MutableState headerHeight$delegate;
    public final MutableState isDragOver$delegate;
    public final MutableState isDragging$delegate;
    public final MutableState layoutInfo$delegate;

    private final Handler mainHandler;
    private final Runnable flushRunnable;
    private Rect pendingRect;
    private boolean forceFlush;

    public SpannableGridState() {
        Looper looper = Looper.getMainLooper();
        this.mainHandler = looper != null ? new Handler(looper) : null;
        this.flushRunnable = new Runnable() {
            @Override
            public void run() {
                flushPendingBounds();
            }
        };

        this.isDragging$delegate = SnapshotStateKt.mutableStateOf$default(Boolean.FALSE);
        this.isDragOver$delegate = SnapshotStateKt.mutableStateOf$default(Boolean.FALSE);
        this.draggingOffset$delegate = SnapshotStateKt.mutableStateOf$default(ZERO_OFFSET);
        this.layoutInfo$delegate = SnapshotStateKt.mutableStateOf$default(new GridLayoutInfo());
        this.boundsInWindow$delegate = SnapshotStateKt.mutableStateOf(
                Rect.Zero,
                new SnapshotMutationPolicy<Rect>() {
                    @Override
                    public boolean equivalent(Rect a, Rect b) {
                        return areBoundsEquivalent(a, b);
                    }
                });
        this.headerHeight$delegate = SnapshotStateKt.mutableStateOf$default(Integer.valueOf(0));
    }

    private static Object createZeroOffset() {
        try {
            Method boxImpl = Offset.class.getMethod("box-impl", long.class);
            return boxImpl.invoke(null, Long.valueOf(0L));
        } catch (ReflectiveOperationException e) {
            throw new RuntimeException("Failed to box Offset.Zero", e);
        }
    }

    private boolean areBoundsEquivalent(Rect a, Rect b) {
        if (a == b) {
            cancelPendingFlush();
            return true;
        }
        if (a == null || b == null) {
            cancelPendingFlush();
            return false;
        }
        if (forceFlush) {
            forceFlush = false;
            return a.equals(b);
        }

        float oldW = a.right - a.left;
        float oldH = a.bottom - a.top;
        float newW = b.right - b.left;
        float newH = b.bottom - b.top;

        if (oldW <= 0f || oldH <= 0f) {
            cancelPendingFlush();
            return false;
        }
        if (Math.abs(oldW - newW) > SIZE_EPSILON || Math.abs(oldH - newH) > SIZE_EPSILON) {
            cancelPendingFlush();
            return false;
        }
        if (isDragging()) {
            cancelPendingFlush();
            return a.equals(b);
        }
        if (a.equals(b)) {
            cancelPendingFlush();
            return true;
        }
        if (b.top < OFF_SCREEN_TOP) {
            cancelPendingFlush();
            return true;
        }
        if (mainHandler == null) {
            return false;
        }

        pendingRect = b;
        mainHandler.removeCallbacks(flushRunnable);
        mainHandler.postDelayed(flushRunnable, SETTLE_DELAY_MS);
        return true;
    }

    private void cancelPendingFlush() {
        pendingRect = null;
        if (mainHandler != null) {
            mainHandler.removeCallbacks(flushRunnable);
        }
    }

    @SuppressWarnings("unchecked")
    private void flushPendingBounds() {
        Rect target = pendingRect;
        pendingRect = null;
        if (target == null) {
            return;
        }
        Rect current = getBoundsInWindow();
        if (target.equals(current)) {
            return;
        }
        forceFlush = true;
        try {
            boundsInWindow$delegate.setValue(target);
        } finally {
            forceFlush = false;
        }
    }

    public final Rect getBoundsInWindow() {
        return (Rect) this.boundsInWindow$delegate.getValue();
    }

    public final GridLayoutInfo getLayoutInfo() {
        return (GridLayoutInfo) this.layoutInfo$delegate.getValue();
    }

    public final boolean isDragging() {
        return ((Boolean) this.isDragging$delegate.getValue()).booleanValue();
    }
}
