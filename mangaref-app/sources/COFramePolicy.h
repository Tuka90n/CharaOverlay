// Standalone GIF timing; no UIKit or platform-private dependencies.
#pragma once
#include <math.h>
#include <stddef.h>

enum { COFrameLimit = 240 };
typedef struct { size_t count; double end[COFrameLimit]; } COFrameTimeline;
typedef struct { size_t index; double untilChange; } COFrameMoment;

static inline int CONormalFrameRate(int mode) {
    return mode == 0 || mode == 15 || mode == 30 ? mode : 20;
}
static inline int COEffectiveFrameRate(int mode, int lowPower, int thermal) {
    int rate = CONormalFrameRate(mode);
    if (thermal >= 3) return 0;
    if ((lowPower || thermal >= 2) && rate > 15) return 15;
    return rate;
}
static inline void COFrameAppend(COFrameTimeline *p, double duration) {
    if (!p || p->count >= COFrameLimit) return;
    if (!isfinite(duration) || duration <= 0 || duration > 3600) duration = .1;
    // Keep the source timeline instead of stretching fast GIFs to the FPS cap.
    duration = fmax(.01, duration);
    double previous = p->count ? p->end[p->count-1] : 0;
    p->end[p->count++] = previous + duration;
}
static inline COFrameMoment COFrameAt(const COFrameTimeline *p, double t, double speed,
                                       double wait, int first) {
    COFrameMoment r = {0, INFINITY};
    if (!p || p->count < 2) return r;
    size_t n = p->count;
    t = !isfinite(t) ? 0 : fmax(t, 0);
    speed = !isfinite(speed) || speed <= 0 ? 1 : fmin(3, fmax(.25,speed));
    wait = !isfinite(wait) ? 0 : fmax(0,fmin(10,wait));
    double total = p->end[n-1]/speed;
    if (first && wait > 0) {
        if (t >= total) {
            // First pass shows frame zero normally. Later cycles replace that
            // frame's own duration with its configured loop hold.
            double d0 = p->end[0]/speed;
            double q = fmod(t-total, wait+total-d0);
            if (q < wait) { r.untilChange = wait-q; return r; }
            t = d0+(q-wait);
        }
    } else {
        t = fmod(t,total+wait);
        if (t >= total) { r.index=n-1; r.untilChange=total+wait-t; return r; }
    }
    size_t a=0,b=n-1;
    while (a<b) { size_t m=a+(b-a)/2; if (p->end[m]/speed<=t) a=m+1; else b=m; }
    r.index=a; r.untilChange=p->end[a]/speed-t;
    if (a==n-1 && !first) r.untilChange+=wait;
    r.untilChange=fmax(.0001,r.untilChange);
    return r;
}
