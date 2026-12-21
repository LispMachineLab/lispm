// SPDX-License-Identifier: AGPL-3.0-or-later
#import <Foundation/Foundation.h>
#include <time.h>
#include "framing.h"
int main(void) {
    NSInteger last=0;
    while (YES) @autoreleasepool {
        int status;
        NSArray *a=readFrame(&status);
        if (!a) return status;
        if (newer(a,&last)) printf("%ld\n",(long)last);
    }
}
