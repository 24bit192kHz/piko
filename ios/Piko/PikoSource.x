// TIMELINE_SHOW_SOURCE_LABEL (timeline_show_source_label): a post page's time line gets the app the
// post was sent from ("… · Twitter for iPhone"), as on Android (ShowSourceLabel + TweetInfoAPI): X no
// longer sends it, so it is read from api.fxtwitter.com/x/status/<id> ("tweet.source"), once per post.
// It goes into the footer item's timeAgo, which X builds and sizes the line from; a late answer
// redraws the line.
// 2026-12-10: fxtwitter's answers (v1 and v2) no longer carry "source", and X sends it to neither
// app, so the label stays empty on Android and iOS alike until fxtwitter brings it back.
#import <UIKit/UIKit.h>
#import <objc/runtime.h>
#import <objc/message.h>
#import "PikoBridge.h"

@interface T1ConversationFooterTextView : UIView
@end

static NSString *const PSNote = @"PikoSourceArrived";
static NSMutableDictionary<NSString *, NSString *> *sources; // id → source ("" = asked, none yet)
static const void *PSKey = &PSKey;

static BOOL PSOn(void) { return [PikoDefaults() boolForKey:@"timeline_show_source_label"]; }

static NSString *PSStatusID(id footer) {
    id vm = ((id (*)(id, SEL))objc_msgSend)(footer, @selector(viewModel));
    id status = [vm respondsToSelector:@selector(tweet)] ? ((id (*)(id, SEL))objc_msgSend)(vm, @selector(tweet)) : nil;
    if (![status respondsToSelector:@selector(statusID)]) return nil;
    long long sid = ((long long (*)(id, SEL))objc_msgSend)(status, @selector(statusID));
    return sid > 0 ? [NSString stringWithFormat:@"%lld", sid] : nil;
}

/// The source if already fetched (any thread).
static NSString *PSKnown(NSString *sid) {
    @synchronized (PSNote) {
        NSString *v = sources[sid];
        return v.length ? v : nil;
    }
}

/// The source if known; otherwise starts the one fetch for it (main thread only).
static NSString *PSSource(NSString *sid) {
    @synchronized (PSNote) {
        if (!sources) sources = [NSMutableDictionary dictionary];
        NSString *known = sources[sid];
        if (known) return known.length ? known : nil;
        if (sources.count > 2000) [sources removeAllObjects];
        sources[sid] = @"";
    }
    NSURL *url = [NSURL URLWithString:[@"https://api.fxtwitter.com/x/status/" stringByAppendingString:sid]];
    NSMutableURLRequest *req = [NSMutableURLRequest requestWithURL:url cachePolicy:NSURLRequestUseProtocolCachePolicy timeoutInterval:5];
    [[NSURLSession.sharedSession dataTaskWithRequest:req completionHandler:^(NSData *data, NSURLResponse *resp, NSError *err) {
        NSString *src = nil;
        BOOL answered = data && [(NSHTTPURLResponse *)resp statusCode] == 200;
        if (data && [(NSHTTPURLResponse *)resp statusCode] == 200) {
            id json = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
            id tweet = [json isKindOfClass:NSDictionary.class] ? json[@"tweet"] : nil;
            id s = [tweet isKindOfClass:NSDictionary.class] ? tweet[@"source"] : nil;
            if ([s isKindOfClass:NSString.class] && [s length]) src = s;
        }
        dispatch_async(dispatch_get_main_queue(), ^{
            if (!src) {
                // No source in the answer: not asked again this run. No answer: asked again after a minute.
                if (!answered) dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 60 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{ @synchronized (PSNote) { [sources removeObjectForKey:sid]; } });
                return;
            }
            @synchronized (PSNote) { sources[sid] = src; }
            [NSNotificationCenter.defaultCenter postNotificationName:PSNote object:sid];
        });
    }] resume];
    return nil;
}

%hook T1ConversationFooterTextView
- (void)updateFooterTextView {
    if (PSOn()) {
        NSString *sid = PSStatusID(self);
        id item = ((id (*)(id, SEL))objc_msgSend)(self, @selector(footerItem));
        if (sid && item) {
            objc_setAssociatedObject(item, PSKey, sid, OBJC_ASSOCIATION_COPY_NONATOMIC);
            PSSource(sid);
            if (!objc_getAssociatedObject(self, PSKey)) {
                __weak UIView *weakSelf = (UIView *)self;
                id token = [NSNotificationCenter.defaultCenter addObserverForName:PSNote object:nil queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification *n) {
                    UIView *me = weakSelf;
                    if (!me || ![PSStatusID(me) isEqualToString:n.object]) return;
                    ((void (*)(id, SEL))objc_msgSend)(me, @selector(updateFooterTextView));
                    [me setNeedsLayout];
                    [me.superview setNeedsLayout];
                }];
                objc_setAssociatedObject(self, PSKey, token, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            }
        }
    }
    %orig;
}
- (void)dealloc {
    id token = objc_getAssociatedObject(self, PSKey);
    if (token) [NSNotificationCenter.defaultCenter removeObserver:token];
    %orig;
}
%end

// The line X draws (and sizes) is built from timeAgo. The source goes on once: NeoFreeBird's location
// suffix, composed from this, then reads back as its own composed text, so neither repeats.
%hook T1ConversationFooterItem
- (NSString *)timeAgo {
    NSString *t = %orig;
    if (t.length == 0 || !PSOn()) return t;
    NSString *sid = objc_getAssociatedObject(self, PSKey);
    NSString *src = sid ? PSKnown(sid) : nil;
    if (!src) return t;
    NSString *suffix = [@" · " stringByAppendingString:src];
    return [t rangeOfString:suffix].location == NSNotFound ? [t stringByAppendingString:suffix] : t;
}
%end

%ctor {
    Class c = objc_getClass("T1ConversationFooterTextView");
    if (c && [c instancesRespondToSelector:@selector(updateFooterTextView)] && [c instancesRespondToSelector:@selector(viewModel)]
        && [c instancesRespondToSelector:@selector(footerItem)]
        && [objc_getClass("T1ConversationFooterItem") instancesRespondToSelector:@selector(timeAgo)]) %init;
}
