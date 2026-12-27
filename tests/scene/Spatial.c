#include "Scene.h"
#include <assert.h>
#include <stdio.h>
#include <stdlib.h>
#include <time.h>
#include <string.h>

enum { N = 10000 };
static HaruBounds bounds[N];
static uint32_t hits[N];
static bool seen[N];

static bool intersects(HaruBounds a, HaruBounds b) {
    return a.right >= b.x && b.right >= a.x && a.bottom >= b.y && b.bottom >= a.y;
}

int main(void) {
    for (int i = 0; i < N; ++i) {
        double x = (i%100)*256, y = (i/100)*180;
        bounds[i] = (HaruBounds){x,y,x+220,y+154};
    }
    HaruIndex *index = haru_index_create(bounds,N);
    assert(index);
    assert(haru_index_query(index,(HaruBounds){0,0,30000,30000},hits,128) == N);
    for (int q = 0; q < 500; ++q) {
        double x = (q*239)%27000-60, y = (q*367)%19000-90;
        HaruBounds rect = {x,y,x+q%10*257+0.1,y+q%7*173+0.1};
        size_t count = haru_index_query(index,rect,hits,N);
        memset(seen,0,sizeof seen);
        for (int i=0; i<count; ++i) {
            assert(hits[i] < N && !seen[hits[i]]);
            seen[hits[i]] = true;
        }
        for (int i=0; i<N; ++i) assert(seen[i] == intersects(rect,bounds[i]));
    }
    uint64_t start = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
    size_t total = 0;
    for (int q=0; q<100000; ++q) {
        double x = (q*239)%24000, y = (q*367)%16000;
        total += haru_index_query(index,(HaruBounds){x,y,x+1440,y+1680},hits,N);
    }
    printf("PASS 500 brute-force comparisons, 10000 objects, %zu hits, %.3f us/query\n",
        total,(clock_gettime_nsec_np(CLOCK_UPTIME_RAW)-start)/1e8);
    haru_index_destroy(index);
}
