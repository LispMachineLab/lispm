// SPDX-License-Identifier: AGPL-3.0-or-later
#import <Cocoa/Cocoa.h>
#import <objc/runtime.h>
#include <fcntl.h>
#include <time.h>
#include "framing.h"
static void emit(long token,const char *op, long gen, long x, long y) {
    static unsigned long serial;
    if (token) printf("%ld.",token);
    printf("%s %ld %ld %ld %lu %llu\n",op,gen,x,y,++serial,
           (unsigned long long)clock_gettime_nsec_np(CLOCK_MONOTONIC));
}
@interface Surface : NSView <NSWindowDelegate,NSTextInputClient>
@property(nonatomic,copy) NSString *preedit;
@property(nonatomic) NSRange imeSelection;
@property(nonatomic) NSPoint imePoint;
@property(nonatomic,strong) NSEvent *inputEvent;
@property(nonatomic,copy) NSArray *rects;
@property(nonatomic,strong) NSImage *picture;

@property(nonatomic) NSInteger generation,token;
@property(nonatomic) BOOL applying;
@end
@implementation Surface
- (BOOL)acceptsFirstMouse:(NSEvent *)event { return YES; }
- (void)windowDidChangeBackingProperties:(NSNotification *)n {
    self.needsDisplay=YES;

}
- (BOOL)acceptsFirstResponder { return YES; }
- (BOOL)hasMarkedText { return _preedit.length>0; }
- (NSRange)markedRange { return self.hasMarkedText ? NSMakeRange(0,_preedit.length) : NSMakeRange(NSNotFound,0); }
- (NSRange)selectedRange { return self.hasMarkedText ? _imeSelection : NSMakeRange(0,0); }
- (NSArray *)validAttributesForMarkedText { return @[]; }
- (NSUInteger)characterIndexForPoint:(NSPoint)point { return NSNotFound; }
- (NSRect)firstRectForCharacterRange:(NSRange)r actualRange:(NSRangePointer)actual {
    if (actual) *actual=self.selectedRange;
    return [self.window convertRectToScreen:[self convertRect:NSMakeRect(_imePoint.x,_imePoint.y,1,20) toView:nil]];
}
- (NSAttributedString *)attributedSubstringForProposedRange:(NSRange)r actualRange:(NSRangePointer)actual {
    if (!_preedit || r.location>_preedit.length || r.length>_preedit.length-r.location) return nil;
    if (actual) *actual=r;
    return [[NSAttributedString alloc] initWithString:[_preedit substringWithRange:r]];
}
- (void)setMarkedText:(id)value selectedRange:(NSRange)range replacementRange:(NSRange)replace {
    NSString *s=[value isKindOfClass:NSString.class]?value:[value string];
    if (s.length>256 || range.location>s.length || range.length>s.length-range.location) return;
    _preedit=[s copy]; _imeSelection=range; self.needsDisplay=YES;
}
- (void)unmarkText {
    NSString *s=_preedit;
    if (s.length) [self insertText:s replacementRange:NSMakeRange(NSNotFound,0)];
}
- (void)cancelPreedit {
    _preedit=nil; [self.inputContext discardMarkedText]; self.needsDisplay=YES;
}
- (void)insertText:(id)value replacementRange:(NSRange)range {
    NSString *s=[value isKindOfClass:NSString.class]?value:[value string];
    _preedit=nil; self.needsDisplay=YES;
    if (s.length>256) { NSBeep(); return; }
    for (NSUInteger i=0;i<s.length;i++) {
        UTF32Char c=[s characterAtIndex:i];
        if (CFStringIsSurrogateHighCharacter(c) && i+1<s.length &&
            CFStringIsSurrogateLowCharacter([s characterAtIndex:i+1])) {
            c=CFStringGetLongCharacterForSurrogatePair(c,[s characterAtIndex:i+1]); i++;
        }
        if (c>=32 && c!=127 && !(c>=0xd800 && c<=0xdfff) && !(c>=0xf700 && c<=0xf8ff))
            emit(_token,"char",_generation,c,0);
    }
    if (fflush(stdout) || ferror(stdout)) _Exit(9);
}
- (void)doCommandBySelector:(SEL)command {
    if (command==@selector(cancelOperation:) && self.hasMarkedText) [self cancelPreedit];
    else if (_inputEvent) emit(_token,"key",_generation,_inputEvent.keyCode,(_inputEvent.modifierFlags>>17)&7);
}
- (BOOL)performKeyEquivalent:(NSEvent *)e {
    // Forward edit shortcuts only. The focused owner must still hold
    // clipboard permission and reads/writes through the service.
    if ((e.modifierFlags & NSEventModifierFlagDeviceIndependentFlagsMask)==NSEventModifierFlagCommand &&
        !self.hasMarkedText && (e.keyCode==8 || e.keyCode==9 || e.keyCode==0)) {
        emit(_token,"key",_generation,e.keyCode,8);
        if (fflush(stdout) || ferror(stdout)) _Exit(9);
        return YES;
    }
    return [super performKeyEquivalent:e];
}
- (void)keyDown:(NSEvent *)e {
    unsigned flags=(unsigned)((e.modifierFlags >> 17) & 7);
    if ((flags&2) || (e.modifierFlags&NSEventModifierFlagCommand)) {
        emit(_token,"key",_generation,e.keyCode,flags|((e.modifierFlags&NSEventModifierFlagCommand)?8:0));
    } else {
        _inputEvent=e;
        [self interpretKeyEvents:@[e]];
        _inputEvent=nil;
    }
    if (fflush(stdout) || ferror(stdout)) _Exit(9);
}
- (void)scrollWheel:(NSEvent *)e {
    if (e.scrollingDeltaY==0) return;
    emit(_token,"scroll",_generation,e.scrollingDeltaY>0 ? -1 : 1,0);
    if (fflush(stdout) || ferror(stdout)) _Exit(9);
}
- (void)rightMouseDown:(NSEvent *)e {[self send:e kind:"context"];}
- (BOOL)isFlipped {return YES;}
- (void)drawRect:(NSRect)dirty {
    [[NSColor colorWithWhite:0.8 alpha:1] setFill]; NSRectFill(dirty);
    for (NSArray *r in self.rects) {
        int c=[r[4] intValue];
        NSColor *color=[NSColor colorWithSRGBRed:((c>>16)&255)/255.0 green:((c>>8)&255)/255.0 blue:(c&255)/255.0 alpha:1];
        if (r.count==6) {
            NSImage *img=self.picture;
            NSSize sz=img.size;
            if (!img || sz.width<1 || sz.height<1) continue;
            NSRect box=NSMakeRect([r[0] doubleValue],[r[1] doubleValue],[r[2] doubleValue],[r[3] doubleValue]);
            [NSGraphicsContext saveGraphicsState];
            NSRectClip(box);
            if ([r[5] isEqual:@"tile"]) {
                [[NSColor colorWithPatternImage:img] setFill];
                NSRectFillUsingOperation(box,NSCompositingOperationSourceOver);
            } else {
                CGFloat a=box.size.width/sz.width,b=box.size.height/sz.height;
                CGFloat scale=[r[5] isEqual:@"center"] ? 1 : ([r[5] isEqual:@"xMidYMid meet"] ? MIN(a,b) : MAX(a,b));
                CGFloat w=sz.width*scale,h=sz.height*scale;
                [img drawInRect:NSMakeRect(NSMidX(box)-w/2,NSMidY(box)-h/2,w,h)
                       fromRect:NSZeroRect operation:NSCompositingOperationSourceOver
                       fraction:1 respectFlipped:YES hints:nil];
            }
            [NSGraphicsContext restoreGraphicsState];
            continue;
        }
        if (r.count==7) {
            NSFont *font=[NSFont systemFontOfSize:[r[2] doubleValue]];
            if ([r[6] isEqual:@"mono"]) font=[NSFont monospacedSystemFontOfSize:15 weight:NSFontWeightRegular];
            NSDictionary *attr=@{NSFontAttributeName:font,NSForegroundColorAttributeName:color};
            CGFloat x=[r[0] doubleValue], y=[r[1] doubleValue]-font.ascender;
            CGFloat limit=[r[3] doubleValue];
            BOOL centered=[r[6] isEqual:@"middle"];
            if (limit>0) {
                [NSGraphicsContext saveGraphicsState];
                NSRectClip(NSMakeRect(centered ? x-limit/2 : x,y,limit,
                    ceil(font.ascender-font.descender+font.leading)+1));
            }
            if (centered) x-=floor([r[5] sizeWithAttributes:attr].width/2);
            [r[5] drawAtPoint:NSMakePoint(x,y) withAttributes:attr];
            if (limit>0) [NSGraphicsContext restoreGraphicsState];
            continue;
        }
        [color setFill];
        NSRectFill(NSMakeRect([r[0] doubleValue],[r[1] doubleValue],[r[2] doubleValue],[r[3] doubleValue]));
    }
    if (self.hasMarkedText) {
        [_preedit drawAtPoint:_imePoint withAttributes:@{NSBackgroundColorAttributeName:NSColor.whiteColor,
            NSForegroundColorAttributeName:NSColor.blackColor, NSUnderlineStyleAttributeName:@1}];
    }
}
- (void)report:(const char *)op {
    if (getenv("LISPM_HOST_TRACE")) fprintf(stderr,"host %s mini=%d visible=%d windows=%lu\n",op,
        self.window.miniaturized,self.window.visible,(unsigned long)NSApp.windows.count);
    if (!_token || _applying) return;
    emit(_token,op,_generation,0,0);
    if (fflush(stdout)||ferror(stdout)) _Exit(9);
}
- (void)windowDidBecomeKey:(NSNotification *)n { [self report:"focus"]; }
- (void)windowDidMiniaturize:(NSNotification *)n { [self report:"min"]; }
- (void)windowDidDeminiaturize:(NSNotification *)n { [self report:"restore"]; }
- (BOOL)windowShouldClose:(NSWindow *)w {
    if (!_token && getenv("LISPM_GEN1")) {
        emit(0,"quit",_generation,0,0);
        fflush(stdout);
        return NO;
    }
    if (!_token) return YES;
    [self report:"close"];
    return NO;
}
- (void)windowWillClose:(NSNotification *)n { if (!_token) [NSApp terminate:nil]; }
- (void)windowDidResignKey:(NSNotification *)n {
    [self cancelPreedit];
    if (_applying) return;
    emit(_token,"cancel",_generation,0,0);
    if (fflush(stdout) || ferror(stdout)) _Exit(9);
}
- (void)windowDidMove:(NSNotification *)n {
    if (_applying || !_generation || !self.window.visible) return;
    NSPoint p=self.window.frame.origin;
    if (getenv("LISPM_HOST_TRACE")) fprintf(stderr,"host moved %.0f %.0f\n",p.x,p.y);
    emit(_token,"origin",_generation,lround(p.x),lround(p.y));
    if (fflush(stdout) || ferror(stdout)) _Exit(9);
}
- (void)windowDidResize:(NSNotification *)n {
    if (_applying) return;
    if (!_token) ++_generation;
    if (getenv("LISPM_HOST_TRACE")) fprintf(stderr,"host resized %.0f %.0f\n",self.frame.size.width,self.frame.size.height);
    emit(_token,"size",_generation,lround(self.frame.size.width),lround(self.frame.size.height));
    if (fflush(stdout) || ferror(stdout)) _Exit(9);
}
- (void)send:(NSEvent *)e kind:(const char *)kind {
    NSPoint p=[self convertPoint:e.locationInWindow fromView:nil];
    if (e.type==NSEventTypeLeftMouseDown) { [self cancelPreedit]; _imePoint=p; }
    emit(_token,kind,_generation,floor(p.x),floor(p.y));
    if (fflush(stdout) || ferror(stdout)) _Exit(9);
}
- (void)mouseDown:(NSEvent *)e {[self send:e kind:(e.clickCount==2 ? "double" : "down")];}
- (void)mouseDragged:(NSEvent *)e {[self send:e kind:"drag"];}
- (void)mouseUp:(NSEvent *)e {[self send:e kind:"up"];}
@end
int main(int argc, const char **argv) {
 @autoreleasepool {
    NSBundle *bundle=NSBundle.mainBundle;
    if ([bundle.bundleIdentifier isEqual:@"org.lispm.foundation.review"] &&
        (argc<2 || strcmp(argv[1],"--desktop"))) {
        NSString *launcher=[bundle.bundlePath.stringByDeletingLastPathComponent
            stringByAppendingPathComponent:@"Start Native Desktop.command"];
        execl("/bin/sh","sh",launcher.fileSystemRepresentation,(char *)NULL);
        perror("LispM launcher");
        return 2;
    }
    if (argc>=2 && !strcmp(argv[1],"--desktop")) {
        NSProcessInfo.processInfo.processName=@"LispM";
        fprintf(stderr,"presenter=%s bundle=%s\n",NSProcessInfo.processInfo.processName.UTF8String,
            (bundle.bundleIdentifier ?: @"source").UTF8String);
    }
 }
 int flags=fcntl(STDOUT_FILENO,F_GETFL);
 if (flags<0 || fcntl(STDOUT_FILENO,F_SETFL,flags|O_NONBLOCK)<0) return 9;
 BOOL desktop=argc>=2 && !strcmp(argv[1],"--desktop");
 @autoreleasepool {
    if (!getenv("LDS_TEST")) {
        uint32_t displays=0;
        if (CGGetActiveDisplayList(0,NULL,&displays)!=kCGErrorSuccess || !displays) {
            fprintf(stderr,"No active display. Start LispM in a graphical macOS login.\n");
            return 7;
        }
    }
    [NSApplication sharedApplication];
    NSWindow.allowsAutomaticWindowTabbing=NO;
    [NSApp setActivationPolicy:NSApplicationActivationPolicyRegular];
    NSWindow *w=[[NSWindow alloc] initWithContentRect:NSMakeRect(0,0,480,300)
      styleMask:NSWindowStyleMaskTitled|NSWindowStyleMaskClosable|NSWindowStyleMaskResizable|NSWindowStyleMaskMiniaturizable
      backing:NSBackingStoreBuffered defer:NO];
    if (desktop && (argc==4 || argc==6))
        [w setContentSize:NSMakeSize(atoi(argv[2]),atoi(argv[3]))];
    Surface *view=[[Surface alloc] initWithFrame:w.contentView.bounds];
    NSString *picture=NSProcessInfo.processInfo.environment[@"LISPM_NATIVE_PICTURE"];
    if (picture.length) view.picture=[[NSImage alloc] initWithContentsOfFile:picture];
    w.tabbingMode=NSWindowTabbingModeDisallowed;
        w.releasedWhenClosed=NO;
    w.contentMinSize=desktop ? NSMakeSize(240,180) : NSMakeSize(120,60);
    w.contentMaxSize=NSMakeSize(8192,8192);
    w.contentView=view; w.delegate=view; [w makeFirstResponder:view]; w.title=desktop ? @"LispM" : @"LispM AppKit — Bevel control test";
    if (getenv("LDS_TEST")) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 8*NSEC_PER_SEC),dispatch_get_global_queue(0,0), ^{
            fprintf(stderr,"NS timeout before interaction completed\n"); _Exit(3);
        });
    }

    NSMenu *bar=[[NSMenu alloc] initWithTitle:@""];
    NSMenuItem *item=[bar addItemWithTitle:@"Window" action:nil keyEquivalent:@""];
    NSMenu *windows=[[NSMenu alloc] initWithTitle:@"Window"];
    [windows addItemWithTitle:@"Minimize" action:@selector(performMiniaturize:) keyEquivalent:@"m"];
    item.submenu=windows;
    NSApp.mainMenu=bar;
    [w center];
    if (desktop && argc==6) {
        NSRect saved=w.frame;
        saved.origin=NSMakePoint(atoi(argv[4]),atoi(argv[5]));
        for (NSScreen *screen in NSScreen.screens) {
            NSRect visible=NSIntersectionRect(saved,screen.visibleFrame);
            if (visible.size.width>=120 && visible.size.height>=60) {
                [w setFrame:[w constrainFrameRect:saved toScreen:screen] display:NO];
                break;
            }
        }
    }
    [view windowDidResize:[NSNotification notificationWithName:NSWindowDidResizeNotification object:w]];
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED,0), ^{
        NSInteger last=0;
        while (YES) @autoreleasepool {
            int status;
            NSArray *packet=readFrame(&status);
            if (!packet) {
                if (status) { fprintf(stderr,"Invalid or incomplete drawing frame\n"); _Exit(status); }
                break;
            }
            if (!newer(packet,&last)) continue;
            dispatch_sync(dispatch_get_main_queue(), ^{
                if (packet.count==4 && [packet[2] isKindOfClass:NSDictionary.class]) {
                    return;
                }
                if ([packet[0] integerValue]!=view.generation) return;
                NSArray *canvas=packet[1][0];

                if (!w.visible && !w.miniaturized) {
                    [w makeKeyAndOrderFront:nil];
                    if (!getenv("LDS_TEST") && w.windowNumber <= 0) {
                        fprintf(stderr, "No WindowServer window. Run in a graphical login session.\n");
                        _Exit(7);
                    }
                }
                if ([canvas[2] integerValue]!=(NSInteger)view.bounds.size.width ||
                    [canvas[3] integerValue]!=(NSInteger)view.bounds.size.height) {
                    [view windowDidResize:[NSNotification notificationWithName:NSWindowDidResizeNotification object:w]];
                    return;
                }
                view.rects=packet.count==4 ? [packet[1] arrayByAddingObjectsFromArray:packet[2]] : packet[1]; view.needsDisplay=YES;

                if (getenv("LDS_TEST") && strcmp(getenv("LDS_TEST"),"windows")) {
                    static int phase;
                    [view display];
                    size_t width=view.bounds.size.width,height=view.bounds.size.height;
                    CGColorSpaceRef space=CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
                    CGContextRef bitmap=CGBitmapContextCreate(NULL,width,height,8,width*4,space,
                        kCGImageAlphaPremultipliedLast|kCGBitmapByteOrder32Big);
                    CGColorSpaceRelease(space);
                    if (!bitmap) _Exit(6);
                    [NSGraphicsContext saveGraphicsState];
                    NSGraphicsContext.currentContext=[NSGraphicsContext graphicsContextWithCGContext:bitmap flipped:YES];
                    [view drawRect:view.bounds];
                    [NSGraphicsContext restoreGraphicsState];
                    int red=((unsigned char *)CGBitmapContextGetData(bitmap))[4*((height/2)*width+width/2)];
                    CGContextRelease(bitmap);
                    fprintf(stderr,"NSView phase %d red %d window %ld visible %d\n", phase,red,(long)w.windowNumber,w.visible);
                    if (desktop) {
                        fprintf(stderr,"Desktop bitmap %zu x %zu\n",width,height);
                        if (abs(red-102)>2) _Exit(8);
                        if (w.windowNumber<=0) fprintf(stderr,"OFFSCREEN ONLY\n");
                        [NSApp terminate:nil]; return;
                    }
                    if (abs(red-(phase==1?136:204))>2) _Exit(4);
                    if (phase==2) { [NSApp terminate:nil]; return; }
                    NSEvent *event=[NSEvent mouseEventWithType:phase?NSEventTypeLeftMouseUp:NSEventTypeLeftMouseDown
                        location:NSMakePoint(NSMidX(view.bounds),NSMidY(view.bounds)) modifierFlags:0
                        timestamp:NSProcessInfo.processInfo.systemUptime windowNumber:w.windowNumber
                        context:nil eventNumber:phase clickCount:1 pressure:1];
                    if (!event) _Exit(5);
                    if (phase++==0) [view mouseDown:event]; else [view mouseUp:event];
                }
            });
        }
        dispatch_async(dispatch_get_main_queue(), ^{[NSApp terminate:nil];});
    });
    [NSApp run];
 }
 return 0;
}
