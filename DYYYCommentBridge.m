#import "DYYYCommentBridge.h"
#import "DYYYCommentBridgePolicy.h"
#import <objc/runtime.h>

static Class DYYYCommentBaseClass(id component) {
    Class base = NSClassFromString(@"_TtCV28AWECommentPanelListSwiftImpl6NEWAPI24CommentCellBaseComponent");
    if (!base || ![component isKindOfClass:base]) return Nil;
    for (NSString *name in @[@"_TtCV28AWECommentPanelListSwiftImpl6NEWAPI24CommentCellLikeComponent",
                             @"_TtCV28AWECommentPanelListSwiftImpl6NEWAPI27CommentCellOldLikeComponent",
                             @"_TtCV28AWECommentPanelListSwiftImpl6NEWAPI27CommentCellDislikeComponent"]) {
        Class cls = NSClassFromString(name);
        if (cls && [component isKindOfClass:cls]) return base;
    }
    return Nil;
}

static Ivar DYYYCommentVerifiedSlot(id object, Class declaring, const char *name,
                                     BOOL reference, size_t size, size_t alignment) {
    if (!object || !declaring || ![object isKindOfClass:declaring]) return NULL;
    Ivar ivar = class_getInstanceVariable(declaring, name);
    if (!ivar || !DYYYCommentSlotValid(ivar_getOffset(ivar), class_getInstanceSize(object_getClass(object)), size, alignment)) return NULL;
    const char *encoding = ivar_getTypeEncoding(ivar);
    if (encoding && *encoding) {
        if (reference ? encoding[0] != '@' : (encoding[0] != 'B' && encoding[0] != 'c')) return NULL;
    } else {
        NSString *version = [NSBundle.mainBundle objectForInfoDictionaryKey:@"CFBundleShortVersionString"];
        if (![version isKindOfClass:NSString.class] || !DYYYCommentVerifiedVersion(version.UTF8String)) return NULL;
    }
    return ivar;
}

static id DYYYCommentObject(id object, Class declaring, const char *name, Class expected) {
    if (!expected) return nil;
    Ivar ivar = DYYYCommentVerifiedSlot(object, declaring, name, YES, sizeof(id), _Alignof(id));
    if (!ivar) return nil;
    id value = object_getIvar(object, ivar);
    return [value isKindOfClass:expected] ? value : nil;
}

id DYYYCommentBindingToken(id component) {
    Class base = DYYYCommentBaseClass(component);
    Class contextClass = NSClassFromString(@"_TtC28AWECommentPanelListSwiftImpl27CommentCellComponentContext");
    return base ? DYYYCommentObject(component, base, "context", contextClass) : nil;
}

id DYYYCommentBoundModel(id component) {
    Class base = DYYYCommentBaseClass(component);
    if (!base) return nil;
    Class modelClass = NSClassFromString(@"AWECommentModel");
    id context = DYYYCommentBindingToken(component);
    Class contextClass = NSClassFromString(@"_TtC28AWECommentPanelListSwiftImpl27CommentCellComponentContext");
    id model = DYYYCommentObject(context, contextClass, "commentModel", modelClass);
    return model ?: DYYYCommentObject(component, base, "data", modelClass);
}

NSNumber *DYYYCommentBindingVisible(id component) {
    id context = DYYYCommentBindingToken(component);
    Class cls = NSClassFromString(@"_TtC28AWECommentPanelListSwiftImpl27CommentCellComponentContext");
    Ivar ivar = DYYYCommentVerifiedSlot(context, cls, "visible", NO, 1, 1);
    if (!ivar) return nil;
    unsigned char flag = 0;
    memcpy(&flag, (const unsigned char *)(__bridge const void *)context + ivar_getOffset(ivar), 1);
    return flag <= 1 ? @(flag != 0) : nil;
}
