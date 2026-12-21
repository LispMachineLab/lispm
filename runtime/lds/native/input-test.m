// SPDX-License-Identifier: AGPL-3.0-or-later
// Source-only NSTextInputClient probe. Use the existing bridge and renderer.
#define main foundation_main
#import "bridge.m"
#undef main

@interface Probe : Surface <NSTextInputClient>
@property(copy) NSString *snapshot;
@property(copy) NSString *marked;
@property NSRange selection, replacement, composition;
@property BOOL pending;
@property(strong) NSPasteboard *board;
@property(strong) NSMutableArray<NSEvent *> *waiting;
@property long serial;
@property NSUInteger anchor;
@end

@implementation Probe
- (NSString *)displayString {
    return self.hasMarkedText ? [_snapshot stringByReplacingCharactersInRange:_replacement withString:_marked] : _snapshot;
}
- (NSRange)selectedRange {
    return self.hasMarkedText ? NSMakeRange(_replacement.location+_composition.location,_composition.length) : _selection;
}
- (BOOL)hasMarkedText { return _marked.length>0; }
- (NSRange)markedRange {
    return self.hasMarkedText ? NSMakeRange(_replacement.location,_marked.length) : NSMakeRange(NSNotFound,0);
}
- (void)discardComposition { _marked=nil; self.needsDisplay=YES; }
- (void)unmarkText {
    if (self.hasMarkedText) [self insertText:_marked replacementRange:_replacement];
}
- (BOOL)validRange:(NSRange)range {
    if (range.location>_snapshot.length || range.length>_snapshot.length-range.location) return NO;
    NSUInteger end=NSMaxRange(range);
    return !(range.location<_snapshot.length && CFStringIsSurrogateLowCharacter([_snapshot characterAtIndex:range.location]))
        && !(end<_snapshot.length && CFStringIsSurrogateLowCharacter([_snapshot characterAtIndex:end]));
}
- (NSArray *)validAttributesForMarkedText { return @[]; }
- (NSAttributedString *)attributedSubstringForProposedRange:(NSRange)range actualRange:(NSRangePointer)outRange {
    NSString *s=self.displayString;
    if (range.location>s.length || range.length>s.length-range.location) return nil;
    if (outRange) *outRange=range;
    return [[NSAttributedString alloc] initWithString:[s substringWithRange:range]];
}
- (CGFloat)left:(NSUInteger)i {
    NSString *s=self.displayString;
    return 12+[[s substringToIndex:MIN(i,s.length)] sizeWithAttributes:@{NSFontAttributeName:[NSFont systemFontOfSize:18]}].width;
}
- (NSRect)firstRectForCharacterRange:(NSRange)range actualRange:(NSRangePointer)actual {
    NSUInteger i=MIN(range.location,self.displayString.length);
    if (actual) *actual=NSMakeRange(i,0);
    return [self.window convertRectToScreen:[self convertRect:NSMakeRect([self left:i],20,1,24) toView:nil]];
}
- (NSUInteger)characterIndexForPoint:(NSPoint)point {
    CGFloat x=[self convertPoint:[self.window convertPointFromScreen:point] fromView:nil].x;
    NSString *s=self.displayString;
    for (NSUInteger i=0;i<s.length;) {
        NSUInteger end=NSMaxRange([s rangeOfComposedCharacterSequenceAtIndex:i]);
        if (x<([self left:i]+[self left:end])/2) return i;
        i=end;
    }
    return s.length;
}
- (void)setMarkedText:(id)value selectedRange:(NSRange)selection replacementRange:(NSRange)range {
    if (_pending) return;
    NSString *s=[value isKindOfClass:NSString.class]?value:[value string];
    if (range.location==NSNotFound) range=self.hasMarkedText?_replacement:_selection;
    if (![self validRange:range] ||
        s.length>256 || selection.location>s.length || selection.length>s.length-selection.location) return;
    _replacement=range; _marked=s; _composition=selection; self.needsDisplay=YES;
}
- (void)insertText:(id)value replacementRange:(NSRange)range {
    if (_pending) { NSBeep(); return; }
    NSString *s=[value isKindOfClass:NSString.class]?value:[value string];
    if (range.location==NSNotFound) range=self.hasMarkedText?_replacement:_selection;
    if (!s || ![self validRange:range] ||
        _snapshot.length-range.length+s.length>256 ||
        [s rangeOfCharacterFromSet:NSCharacterSet.controlCharacterSet].location!=NSNotFound) { NSBeep(); return; }
    [self discardComposition];
    NSData *bytes=[s dataUsingEncoding:NSUTF8StringEncoding];
    if (!bytes) return;
    _pending=YES;
    printf("replace 1 %lu %lu %ld %llu %s\n",range.location,NSMaxRange(range),++_serial,
        (unsigned long long)clock_gettime_nsec_np(CLOCK_MONOTONIC),
        bytes.length?[bytes base64EncodedStringWithOptions:0].UTF8String:"-");
    if (fflush(stdout)||ferror(stdout)) _Exit(9);
}
- (void)doCommandBySelector:(SEL)sel {
    if (sel==@selector(cancelOperation:)) [self discardComposition];
    else if (sel==@selector(moveLeft:) || sel==@selector(moveRight:)) {
        BOOL right=sel==@selector(moveRight:);
        NSUInteger i=right?NSMaxRange(_selection):_selection.location;
        if (!_selection.length && right && i<_snapshot.length)
            i=NSMaxRange([_snapshot rangeOfComposedCharacterSequenceAtIndex:i]);
        else if (!_selection.length && !right && i)
            i=[_snapshot rangeOfComposedCharacterSequenceAtIndex:i-1].location;
        _selection=NSMakeRange(i,0);
        self.needsDisplay=YES;
    }
    else if (sel==@selector(deleteBackward:)) {
        NSRange r=_selection;
        if (!r.length && r.location) r=[_snapshot rangeOfComposedCharacterSequenceAtIndex:r.location-1];
        if (r.length) [self insertText:@"" replacementRange:r];
    }
}
- (void)keyDown:(NSEvent *)e {
    if (_pending) {
        if (!_waiting) _waiting=[NSMutableArray array];
        if (_waiting.count<32) [_waiting addObject:e]; else NSBeep();
        return;
    }
    [self interpretKeyEvents:@[e]];
}
- (void)continueInput {
    while (!_pending && _waiting.count) {
        NSEvent *next=_waiting.firstObject;
        [_waiting removeObjectAtIndex:0];
        if (NSProcessInfo.processInfo.systemUptime-next.timestamp>.75 || !self.window.keyWindow) {
            [_waiting removeAllObjects]; NSBeep(); break;
        }
        [self keyDown:next];
    }
}
- (BOOL)performKeyEquivalent:(NSEvent *)e {
    if (!(e.modifierFlags & NSEventModifierFlagCommand) || self.hasMarkedText || _pending) return NO;
    return [self shortcut:e.charactersIgnoringModifiers.lowercaseString];
}
- (BOOL)shortcut:(NSString *)key {
    if ([key isEqual:@"a"]) { _selection=NSMakeRange(0,_snapshot.length); self.needsDisplay=YES; }
    else if ([key isEqual:@"v"]) [self insertText:[(_board ?: NSPasteboard.generalPasteboard) stringForType:NSPasteboardTypeString] replacementRange:_selection];
    else if (([key isEqual:@"c"] || [key isEqual:@"x"]) && _selection.length) {
        NSPasteboard *pb=_board ?: NSPasteboard.generalPasteboard;
        [pb clearContents];
        if ([pb setString:[_snapshot substringWithRange:_selection] forType:NSPasteboardTypeString] && [key isEqual:@"x"])
            [self insertText:@"" replacementRange:_selection];
    } else return NO;
    return YES;
}
- (void)mouseDown:(NSEvent *)e {
    if (!_pending && !self.hasMarkedText) {
        _selection=NSMakeRange([self characterIndexForPoint:[self.window convertPointToScreen:e.locationInWindow]],0);
        _anchor=_selection.location;
        self.needsDisplay=YES;
    }
}
- (void)mouseUp:(NSEvent *)e {}
- (void)mouseDragged:(NSEvent *)e {
    if (_pending || self.hasMarkedText || _anchor>_snapshot.length) return;
    NSUInteger i=[self characterIndexForPoint:[self.window convertPointToScreen:e.locationInWindow]];
    _selection=NSMakeRange(MIN(i,_anchor),MAX(i,_anchor)-MIN(i,_anchor));
    self.needsDisplay=YES;
}
- (void)scrollWheel:(NSEvent *)e {}
- (void)rightMouseDown:(NSEvent *)e {}
- (void)windowDidResize:(NSNotification *)n {}
- (void)windowDidResignKey:(NSNotification *)n { [_waiting removeAllObjects]; [self discardComposition]; [self.inputContext discardMarkedText]; }
- (void)drawRect:(NSRect)dirty {
    NSRange r=self.selectedRange;
    CGFloat x=[self left:r.location],w=MAX(1,[self left:NSMaxRange(r)]-x);
    self.rects=@[@[@0,@0,@640,@80,@0xffffff],@[@(x),@20,@(w),@24,@0x99ccff],
                 @[@12,@38,@18,@0,@0,self.displayString,@"start"]];
    [super drawRect:dirty];
}
@end
int main(int argc,const char **argv) {
 @autoreleasepool {
    BOOL clipboard=argc>1 && !strcmp(argv[1],"--clipboard");
    [NSApplication sharedApplication];
    Probe *v=[[Probe alloc] initWithFrame:NSMakeRect(0,0,640,80)];
    v.snapshot=@"";
    if (argc>1) {
        if (clipboard) {
            v.board=[NSPasteboard pasteboardWithUniqueName];
            if (!v.board || ![v.board setString:@"probe" forType:NSPasteboardTypeString]) return 7;
        }
        [v setMarkedText:@"é" selectedRange:NSMakeRange(2,0) replacementRange:NSMakeRange(NSNotFound,0)];
        if (!v.hasMarkedText || ![v.displayString isEqual:@"é"]) return 4;
        [v discardComposition];
        [v setMarkedText:@"ไทย" selectedRange:NSMakeRange(3,0) replacementRange:NSMakeRange(NSNotFound,0)];
        if (!v.hasMarkedText || v.selectedRange.location!=3 || v.snapshot.length) return 4;
        [v insertText:@"ไทย😀" replacementRange:NSMakeRange(NSNotFound,0)];
    } else {
        [NSApp setActivationPolicy:NSApplicationActivationPolicyRegular];
        NSWindow *w=[[NSWindow alloc] initWithContentRect:v.bounds styleMask:NSWindowStyleMaskTitled|NSWindowStyleMaskClosable backing:NSBackingStoreBuffered defer:NO];
        w.releasedWhenClosed=NO; w.delegate=v; w.contentView=v; w.title=@"LispM • Internal ESL input test";
        [w center]; [w makeFirstResponder:v]; [w makeKeyAndOrderFront:nil];
        if (w.windowNumber<=0) return 7;
    }
    dispatch_async(dispatch_get_global_queue(0,0),^{
        NSInteger last=0;
        while (YES) @autoreleasepool {
            int rc;
            NSArray *packet=readFrame(&rc);
            if (!packet || !newer(packet,&last)) _Exit(10);
            dispatch_sync(dispatch_get_main_queue(),^{
                NSArray *text=packet[1][1];
                if (!v.pending || [packet.lastObject integerValue]!=v.serial || text.count!=7) _Exit(11);
                v.snapshot=text[5]; v.selection=NSMakeRange([packet[1][2][0] unsignedIntegerValue],0);
                v.pending=NO; v.needsDisplay=YES;
                [v continueInput];
                if (argc>1) {
                    if (clipboard && v.serial==2) {
                        if (v.snapshot.length || ![v shortcut:@"v"]) _Exit(16);
                        return;
                    }
                    if (![v.snapshot isEqual:@"ไทย😀"] || v.selection.location!=5 ||
                        [v validRange:NSMakeRange(4,0)]) _Exit(5);
                    [v doCommandBySelector:@selector(moveLeft:)];
                    if (v.selection.location!=3) _Exit(17);
                    if (clipboard && v.serial==1) {
                        if (![v shortcut:@"a"] || ![v shortcut:@"c"] ||
                            ![[v.board stringForType:NSPasteboardTypeString] isEqual:v.snapshot] ||
                            ![v shortcut:@"x"]) _Exit(18);
                        return;
                    }
                    if (clipboard) [v.board releaseGlobally];
                    _Exit(0);
                }
            });
        }
    });
    [NSApp run];
 }
 return 0;
}
