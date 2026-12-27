#import <QuartzCore/QuartzCore.h>
#import <Metal/Metal.h>
#import "Scene.h"
#include <stdio.h>

int main(void) {
    @autoreleasepool {
        if (!MTLCreateSystemDefaultDevice()) {
            fprintf(stderr, "Metal device unavailable\n");
            return 77;
        }
        CAMetalLayer *layer = [CAMetalLayer layer];
        layer.frame = CGRectMake(0, 0, 640, 480);
        layer.opaque = NO;
        HaruScene *scene = haru_scene_create((__bridge void *)layer);
        if (!scene) { fprintf(stderr, "No Doodle Metal scene\n"); return 1; }
        HaruSegment lines[500];
        for (int i = 0; i < 500; ++i)
            lines[i] = (HaruSegment){i, i, i+80, i+20, i%2, true, i%3==0};
        HaruBox box = {20, 40, 180, 60, true};
        HaruColor color = {42,100,230,255};
        for (int i = 0; i < 30; ++i) {
            @autoreleasepool {
                if (!haru_scene_draw(scene, 640, 480, 2, -i, 20, 1, color, color, lines, 500, &box, 1)) {
                    fprintf(stderr, "Submission failed at frame %d\n", i);
                    return 2;
                }
            }
        }
        haru_scene_destroy(scene);
        puts("PASS 30 Metal frames, 500 segments each");
    }
}
