#include "Scene.h"
#include <stdlib.h>
#ifdef HARU_DOODLE
#include "doodle_spatial.h"

struct HaruIndex { DdSpatialIndex *tree; };
typedef struct { uint32_t *out; size_t size, capacity; } Results;

static DdBounds convert(HaruBounds b) { return (DdBounds){b.x, b.y, b.right, b.bottom}; }
static bool collect(DdId id, DdBounds bounds, void *data) {
    Results *r = data;
    if (r->size < r->capacity) r->out[r->size] = (uint32_t)(id.lo - 1);
    ++r->size;
    return true;
}

HaruIndex *haru_index_create(const HaruBounds *bounds, size_t count) {
    if (!bounds || !count || count > UINT32_MAX/2) return NULL;
    HaruIndex *index = calloc(1,sizeof *index);
    if (!index) return NULL;
    index->tree = dd_spatial_create(&(DdSpatialDesc){.initial_capacity = (uint32_t)count});
    DdSpatialEntry *entries = calloc(count,sizeof *entries);
    if (!entries || !index->tree) { free(entries); haru_index_destroy(index); return NULL; }
    for (size_t i=0; i<count; ++i)
        entries[i] = (DdSpatialEntry){{0,i+1},convert(bounds[i])};
    bool ok = dd_spatial_bulk_load(index->tree, entries, (uint32_t)count);
    free(entries);
    if (!ok) { haru_index_destroy(index); return NULL; }
    return index;
}
size_t haru_index_query(const HaruIndex *index, HaruBounds rect, uint32_t *out, size_t capacity) {
    Results result = {out,0,capacity};
    if (index) dd_spatial_visit_rect(index->tree,convert(rect),collect,&result);
    return result.size;
}
void haru_index_destroy(HaruIndex *index) {
    if (index && index->tree) dd_spatial_destroy(index->tree);
    free(index);
}
#else
HaruIndex *haru_index_create(const HaruBounds *bounds, size_t count) { return NULL; }
size_t haru_index_query(const HaruIndex *index, HaruBounds rect, uint32_t *out, size_t capacity) { return 0; }
void haru_index_destroy(HaruIndex *index) {}
#endif
