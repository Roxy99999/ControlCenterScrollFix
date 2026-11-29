#import "ControlCenterScrollFixRootListController.h"
#import <UIKit/UIKit.h>

@implementation ControlCenterScrollFixRootListController

// 明确告诉 PSListController 从本 bundle 里找 Root.plist。
- (NSBundle *)bundle {
    return [NSBundle bundleForClass:[self class]];
}

// 必须写进父类真实的 _specifiers ivar，否则页面能打开但一行都不显示。
- (NSArray *)specifiers {
    if (!_specifiers) {
        _specifiers = [self loadSpecifiersFromPlistName:@"Root" target:self];
    }
    return _specifiers;
}

// 「关注插件作者」：先试酷安 scheme，失败回退网页。
- (void)followAuthor {
    NSURL *appURL = [NSURL URLWithString:@"coolmarket://u/3537755"];
    NSURL *webURL = [NSURL URLWithString:@"http://www.coolapk.com/u/3537755"];
    UIApplication *app = [UIApplication sharedApplication];
    [app openURL:appURL options:@{} completionHandler:^(BOOL success) {
        if (!success) {
            dispatch_async(dispatch_get_main_queue(), ^{
                [app openURL:webURL options:@{} completionHandler:nil];
            });
        }
    }];
}

@end
