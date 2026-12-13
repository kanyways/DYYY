// macOS 回归夹具：悬浮按钮测试只依赖该查询，避免拖入完整全屏协调器与宿主头文件。
#import "DYYYFullscreenCoordinator.h"

@implementation DYYYFullscreenCoordinator

+ (BOOL)usesRecommendedLayoutForController:(UIViewController *)controller {
    return NO;
}

@end
