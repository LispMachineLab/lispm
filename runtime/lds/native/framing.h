// SPDX-License-Identifier: AGPL-3.0-or-later
#include <arpa/inet.h>
#include <errno.h>
#include <unistd.h>
#include <poll.h>
#define FRAME_MAX (2u * 1024u * 1024u)

// EOF is clean only between frames. A stalled producer cannot hold a partial
// message forever. Never run this reader on the AppKit thread.
static int exactRead(void *dst, size_t n, BOOL header) {
    size_t offset=0;
    uint64_t start=clock_gettime_nsec_np(CLOCK_MONOTONIC);
    while (offset<n) {
        if (!header || offset) {
            uint64_t elapsed=(clock_gettime_nsec_np(CLOCK_MONOTONIC)-start)/1000000;
            if (elapsed>=3000) return -1;
            struct pollfd p={STDIN_FILENO,POLLIN,0};
            int rc=poll(&p,1,3000-(int)elapsed);
            if (rc<0 && errno==EINTR) continue;
            if (rc<=0) return -1;
        }
        ssize_t got=read(STDIN_FILENO,(char *)dst+offset,n-offset);
        if (got<0 && errno==EINTR) continue;
        if (!got && header && !offset) return 0;
        if (got<=0) return -1;
        if (!offset) start=clock_gettime_nsec_np(CLOCK_MONOTONIC);
        offset+=(size_t)got;
    }
    return 1;
}
static BOOL whole(id v,long lo,long hi) {
    if (![v isKindOfClass:NSNumber.class] || CFGetTypeID((__bridge CFTypeRef)v)==CFBooleanGetTypeID()) return NO;
    double d=[v doubleValue];
    return d>=lo && d<=hi && floor(d)==d;
}
static BOOL validFrame(NSArray *a) {
    if (![a isKindOfClass:NSArray.class] || (a.count!=3 && a.count!=4) ||
        !whole(a[0],1,9007199254740991L) || !whole(a.lastObject,1,9007199254740991L)) return NO;
    NSUInteger stop=a.count-1;
    if (a.count==4 && [a[2] isKindOfClass:NSDictionary.class]) {
        NSDictionary *m=a[2];
        if (!whole(m[@"window"],1,9007199254740991L) ||
            !whole(m[@"parent"],0,9007199254740991L) ||
            !whole(m[@"x"],-32768,32768) || !whole(m[@"y"],-32768,32768) ||
            !whole(m[@"width"],1,8192) || !whole(m[@"height"],1,8192) ||
            !whole(m[@"state"],0,3) || !whole(m[@"focus"],0,1) ||
            ![m[@"title"] isKindOfClass:NSString.class] || [m[@"title"] length]>256) return NO;
        stop=2;
    }
    for (NSUInteger i=1;i<stop;i++) {
        NSArray *ops=a[i];
        if (![ops isKindOfClass:NSArray.class] || !ops.count || ops.count>32768) return NO;
        for (NSArray *r in ops) {
            if (![r isKindOfClass:NSArray.class] || r.count<5 || r.count>7 ||
                !whole(r[0],-65536,65536) || !whole(r[1],-65536,65536) ||
                !whole(r[2],1,65536) || !whole(r[3],0,65536) || !whole(r[4],0,0xffffff)) return NO;
            if (r.count==6 && ![@[@"center",@"tile",@"xMidYMid meet",@"xMidYMid slice"] containsObject:r[5]]) return NO;
            if (r.count==7 && (![r[5] isKindOfClass:NSString.class] || [r[5] length]>16384 ||
                ![@[@"start",@"middle",@"mono"] containsObject:r[6]] || [r[2] integerValue]>512)) return NO;
        }
        NSArray *canvas=ops.firstObject;
        if (canvas.count!=5 || !whole(canvas[2],1,8192) || !whole(canvas[3],1,8192)) return NO;
    }
    return YES;
}
static NSArray *readFrame(int *status) {
    uint32_t net;
    int rc=exactRead(&net,sizeof(net),YES);
    *status=rc==0 ? 0 : 10;
    if (rc!=1) return nil;
    uint32_t size=ntohl(net);
    if (!size || size>FRAME_MAX) return nil;
    NSMutableData *data=[NSMutableData dataWithLength:size];
    if (exactRead(data.mutableBytes,size,NO)!=1) return nil;
    NSArray *a=[NSJSONSerialization JSONObjectWithData:data options:0 error:NULL];
    return validFrame(a) ? a : nil;
}
static BOOL newer(NSArray *a,NSInteger *last) {
    NSInteger seq=[a.lastObject integerValue];
    if (seq<=*last) return NO;
    *last=seq;
    return YES;
}
