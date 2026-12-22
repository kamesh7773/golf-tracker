#ifndef CDIFF_H
#define CDIFF_H
#include <stdint.h>

typedef struct {
    float x, y;
    float area;
    float width, height;
    float peak;
    float strength;
} CDBlob;

void cd_residual(const uint8_t *cur, const uint8_t *a, const uint8_t *b,
                 const uint8_t *c, const uint8_t *d, uint8_t *out, int count);
void cd_clean(uint8_t *residual, int width, int height, int tile, int floor, int maxPixels);
int cd_blobs(uint8_t *residual, int width, int height, int maxArea,
             int tile, int maxPerTile, CDBlob *out, int maxBlobs);
#endif
