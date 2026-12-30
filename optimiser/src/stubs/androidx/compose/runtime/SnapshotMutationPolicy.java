package androidx.compose.runtime;

public interface SnapshotMutationPolicy<T> {
    boolean equivalent(T a, T b);
}
