#include <stddef.h>
#include <stdbool.h>
#include <stdint.h>

typedef struct HaruScene HaruScene;
typedef struct {
    float x, y, endX, endY;
    bool dashed, head, active;
    float stroke;
    uint8_t r,g,b,a;
} HaruSegment;
typedef struct { float x, y, width, height; bool active; } HaruBox;
typedef struct { uint8_t r, g, b, a; } HaruColor;

HaruScene *haru_scene_create(void *layer);
void haru_scene_destroy(HaruScene *scene);
bool haru_scene_draw(HaruScene *scene, double width, double height, double scale,
                     float x, float y, float zoom, HaruColor tint, HaruColor secondary,
                     const HaruSegment *segments, size_t count,
                     const HaruBox *boxes, size_t boxCount);

typedef struct { double x, y, right, bottom; } HaruBounds;
typedef struct HaruIndex HaruIndex;
HaruIndex *haru_index_create(const HaruBounds *bounds, size_t count);
size_t haru_index_query(const HaruIndex *index, HaruBounds rect, uint32_t *results, size_t capacity);
void haru_index_destroy(HaruIndex *index);
uint64_t haru_scene_gpu_ns(HaruScene *scene);
