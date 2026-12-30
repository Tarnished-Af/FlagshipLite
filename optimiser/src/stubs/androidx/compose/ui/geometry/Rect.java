package androidx.compose.ui.geometry;

public final class Rect {
    public static final Rect Zero = new Rect(0f, 0f, 0f, 0f);
    public final float left;
    public final float top;
    public final float right;
    public final float bottom;

    public Rect(float left, float top, float right, float bottom) {
        this.left = left;
        this.top = top;
        this.right = right;
        this.bottom = bottom;
    }
}
