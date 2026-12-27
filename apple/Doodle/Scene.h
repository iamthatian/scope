#include <stddef.h>
#include <stdbool.h>
#include <stdint.h>

typedef struct HaruScene HaruScene;
typedef struct {
    float x, y, endX, endY;
    bool dashed, head, active;
} HaruSegment;
typedef struct { uint8_t r, g, b, a; } HaruColor;

HaruScene *haru_scene_create(void *layer);
void haru_scene_destroy(HaruScene *scene);
bool haru_scene_draw(HaruScene *scene, double width, double height, double scale,
                     float x, float y, float zoom, HaruColor tint, HaruColor secondary,
                     const HaruSegment *segments, size_t count);
