#include "cdiff.h"
#include <stdlib.h>

static inline uint8_t mn(uint8_t a, uint8_t b) { return a < b ? a : b; }
static inline uint8_t mx(uint8_t a, uint8_t b) { return a > b ? a : b; }

/* How far a pixel is outside the range it had in four neighbouring frames.
   A moving ball stands out; a leaf that keeps swaying mostly does not. */
void cd_residual(const uint8_t *restrict cur, const uint8_t *restrict a,
                 const uint8_t *restrict b, const uint8_t *restrict c,
                 const uint8_t *restrict d, uint8_t *restrict out, int count) {
    for (int i = 0; i < count; i++) {
        uint8_t hi = mx(mx(a[i], b[i]), mx(c[i], d[i]));
        uint8_t lo = mn(mn(a[i], b[i]), mn(c[i], d[i]));
        uint8_t up = mx(cur[i], hi) - hi;
        uint8_t down = lo - mn(cur[i], lo);
        out[i] = mx(up, down);
    }
}

/* Clears weak pixels, judging each tile on its own, so a moving golfer in one
   part of the picture does not hide a faint ball in a quiet part. */
void cd_clean(uint8_t *residual, int width, int height, int tile, int floor, int maxPixels) {
    for (int ty = 0; ty < height; ty += tile) {
        for (int tx = 0; tx < width; tx += tile) {
            int yEnd = ty + tile < height ? ty + tile : height;
            int xEnd = tx + tile < width ? tx + tile : width;
            int hist[256] = {0};
            for (int y = ty; y < yEnd; y++)
                for (int x = tx; x < xEnd; x++) {
                    /* Nearly all pixels are weak and never looked up, so skipping them is much faster. */
                    uint8_t v = residual[y * width + x];
                    if (v > floor) hist[v]++;
                }
            int total = 0, t = 255;
            while (t > floor && total + hist[t] <= maxPixels) total += hist[t--];
            for (int y = ty; y < yEnd; y++)
                for (int x = tx; x < xEnd; x++)
                    if (residual[y * width + x] <= t) residual[y * width + x] = 0;
        }
    }
}

static int stronger(const void *l, const void *r) {
    float a = ((const CDBlob *)l)->strength, b = ((const CDBlob *)r)->strength;
    return (a < b) - (a > b);
}

/* Groups touching pixels that are not zero, keeping the strongest few per tile.
   Clears `residual`. */
int cd_blobs(uint8_t *residual, int width, int height, int maxArea,
             int tile, int maxPerTile, CDBlob *out, int maxBlobs) {
    int capacity = 1024, n = 0;
    CDBlob *all = malloc(sizeof(CDBlob) * capacity);
    int stackCapacity = 4096;
    int *stack = malloc(sizeof(int) * stackCapacity);
    int total = width * height;
    for (int start = 0; start < total; start++) {
        if (!residual[start]) continue;
        int top = 0, area = 0, peak = residual[start];
        int x0 = width, x1 = 0, y0 = height, y1 = 0;
        double sx = 0, sy = 0, sw = 0;
        stack[top++] = start;
        residual[start] = 0;
        while (top > 0) {
            int idx = stack[--top];
            int x = idx % width, y = idx / width;
            area++;
            sx += x; sy += y; sw += 1;
            if (x < x0) x0 = x;
            if (x > x1) x1 = x;
            if (y < y0) y0 = y;
            if (y > y1) y1 = y;
            for (int dy = -1; dy <= 1; dy++) {
                int ny = y + dy;
                if (ny < 0 || ny >= height) continue;
                for (int dx = -1; dx <= 1; dx++) {
                    int nx = x + dx;
                    if (nx < 0 || nx >= width) continue;
                    int ni = ny * width + nx;
                    if (!residual[ni]) continue;
                    if (residual[ni] > peak) peak = residual[ni];
                    residual[ni] = 0;
                    if (top == stackCapacity) {
                        stackCapacity *= 2;
                        stack = realloc(stack, sizeof(int) * stackCapacity);
                    }
                    stack[top++] = ni;
                }
            }
        }
        if (area > maxArea) continue;
        if (n == capacity) {
            capacity *= 2;
            all = realloc(all, sizeof(CDBlob) * capacity);
        }
        CDBlob blob = {(float)(sx / sw), (float)(sy / sw), (float)area,
                       (float)(x1 - x0 + 1), (float)(y1 - y0 + 1), (float)peak, 0};
        int cappedArea = area > 40 ? 40 : area;
        blob.strength = (float)peak * (1.0f + 0.25f * (float)cappedArea);
        all[n++] = blob;
    }
    qsort(all, n, sizeof(CDBlob), stronger);
    int columns = (width + tile - 1) / tile, rows = (height + tile - 1) / tile;
    int *used = calloc(columns * rows, sizeof(int));
    int kept = 0;
    for (int i = 0; i < n && kept < maxBlobs; i++) {
        int t = (int)all[i].y / tile * columns + (int)all[i].x / tile;
        if (used[t]++ < maxPerTile) out[kept++] = all[i];
    }
    free(used);
    free(all);
    free(stack);
    return kept;
}
