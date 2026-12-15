// 修改移植自 DY778（https://github.com/jijiang2333/DY778），MIT License，Copyright (c) 2026 JiJiang778，详见 THIRD_PARTY_NOTICES.md。
#import <UIKit/UIKit.h>
#import <objc/runtime.h>
#import <objc/message.h>

typedef NS_ENUM(NSUInteger, DYYYConfirmActionType) {
    DYYYConfirmActionLike,
    DYYYConfirmActionFavorite,
    DYYYConfirmActionFollow,
    DYYYConfirmActionCommentLike,
    DYYYConfirmActionCommentDislike,
    DYYYConfirmActionCount,
};

typedef NS_ENUM(NSUInteger, DYYYConfirmIntent) {
    DYYYConfirmIntentToggle,
    DYYYConfirmIntentAdd,
    DYYYConfirmIntentRemove,
};

FOUNDATION_EXPORT NSString *const DYYYConfirmLikeEnabledKey;
FOUNDATION_EXPORT NSString *const DYYYConfirmFavoriteEnabledKey;
FOUNDATION_EXPORT NSString *const DYYYConfirmFollowEnabledKey;
FOUNDATION_EXPORT NSString *const DYYYConfirmCommentLikeEnabledKey;
FOUNDATION_EXPORT NSString *const DYYYConfirmCommentDislikeEnabledKey;
FOUNDATION_EXPORT NSNotificationName const DYYYConfirmThemeDidChangeNotification;

FOUNDATION_EXPORT void DYYYConfirmEnsureDefaults(void);
FOUNDATION_EXPORT BOOL DYYYConfirmEnabled(DYYYConfirmActionType action);
FOUNDATION_EXPORT BOOL DYYYConfirmIsReplaying(DYYYConfirmActionType action);
FOUNDATION_EXPORT id DYYYConfirmRead(id object, NSString *key);
FOUNDATION_EXPORT UIWindow *DYYYConfirmActiveWindow(void);
FOUNDATION_EXPORT UIColor *DYYYConfirmAccent(DYYYConfirmActionType action);
FOUNDATION_EXPORT UIColor *DYYYConfirmAccentForeground(void);
FOUNDATION_EXPORT UIColor *DYYYConfirmCardBackground(void);
FOUNDATION_EXPORT UIUserInterfaceStyle DYYYConfirmUserInterfaceStyle(void);

FOUNDATION_EXPORT void DYYYConfirmGuard(DYYYConfirmActionType action, DYYYConfirmIntent intent,
                                  id owner, id subject, dispatch_block_t operation,
                                  dispatch_block_t cancellation, dispatch_block_t confirmedUnfollow);
