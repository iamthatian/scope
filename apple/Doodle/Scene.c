#include "Scene.h"
#ifdef HARU_DOODLE
#include "doodle_draw.h"
#include <stdlib.h>
#include <math.h>

struct HaruScene {
    DdGpuDevice *device;
    DdGpuSurface *surface;
    DdDrawContext *draw;
    uint32_t width, height;
};

void haru_scene_destroy(HaruScene *s) {
    if (!s) return;
    if (s->device) dd_gpu_wait_idle(s->device);
    if (s->draw) dd_draw_destroy(s->draw);
    if (s->surface) dd_gpu_surface_destroy(s->surface);
    if (s->device) dd_gpu_device_destroy(s->device);
    free(s);
}

HaruScene *haru_scene_create(void *layer) {
    HaruScene *s = calloc(1, sizeof *s);
    if (!s) return NULL;
    s->device = dd_gpu_device_create(&(DdGpuDeviceDesc){.preferred_backend = DD_GPU_BACKEND_METAL});
    if (s->device) {
        s->surface = dd_gpu_surface_create(s->device, &(DdGpuSurfaceDesc){.native_layer=layer, .vsync=true});
        s->draw = dd_draw_create(&(DdDrawDesc){.device=s->device, .color_format=DD_GPU_FORMAT_BGRA8_UNORM});
    }
    if (s->surface && s->draw) return s;
    haru_scene_destroy(s);
    return NULL;
}

bool haru_scene_draw(HaruScene *s, double w, double h, double scale,
                     float x, float y, float z, HaruColor tint, HaruColor secondary,
                     const HaruSegment *segments, size_t count) {
    if (!s || !(w > 0 && h > 0 && z > 0 && scale > 0)) return false;
    uint32_t pw = ceil(w * scale), ph = ceil(h * scale);
    if (pw != s->width || ph != s->height) {
        dd_gpu_surface_resize(s->surface, pw, ph);
        s->width = pw;
        s->height = ph;
    }
    if (dd_draw_begin_frame(s->draw, w, h, scale) != DD_OK) return false;
    bool ok = true;
    for (size_t i = 0; i < count; ++i) {
        HaruSegment e = segments[i];
        DdVec2f a = {x + e.x*z, y + e.y*z}, b = {x + e.endX*z, y + e.endY*z};
        if (fmaxf(a.x,b.x) < -10*z || fmaxf(a.y,b.y) < -10*z ||
            fminf(a.x,b.x) > w+10*z || fminf(a.y,b.y) > h+10*z) continue;
        HaruColor c = e.active ? tint : secondary;
        DdColor color = {c.r,c.g,c.b,c.a};
        float t = (e.active ? 2.4f : 1.5f)*z;
        ok &= (e.dashed ? dd_draw_dashed_line(s->draw,a,b,t,color,DD_CAP_ROUND,5*z,4*z,0)
                        : dd_draw_line(s->draw,a,b,t,color,DD_CAP_ROUND)) == DD_OK;
        if (e.head) {
            float angle = atan2f(b.y-a.y,b.x-a.x);
            ok &= dd_draw_triangle(s->draw,b.x-4*z*cosf(angle),b.y-4*z*sinf(angle),
                                   8*z,8*z,angle,color,DD_COLOR_TRANSPARENT,0) == DD_OK;
        }
    }
    return dd_draw_end_frame_surface(s->draw,s->surface,(DdGpuClearColor){0}) != 0 && ok;
}
#else
HaruScene *haru_scene_create(void *layer) { return NULL; }
void haru_scene_destroy(HaruScene *s) {}
bool haru_scene_draw(HaruScene *s, double w, double h, double scale, float x, float y, float z,
                     HaruColor tint, HaruColor secondary, const HaruSegment *segments, size_t count) {
    return false;
}
#endif
