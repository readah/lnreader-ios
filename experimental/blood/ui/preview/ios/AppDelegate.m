// Fixture-only native iOS host. It gets its own bundle/container and never opens an LNReader store.
#import <UIKit/UIKit.h>
#import "BloodApp.h"
#import "BloodViewController.h"

@interface LNReaderPreviewSceneDelegate : UIResponder <UIWindowSceneDelegate>
@property(nonatomic, strong) UIWindow *window;
@end
@implementation LNReaderPreviewSceneDelegate
- (void)scene:(UIScene *)scene willConnectToSession:(UISceneSession *)session
      options:(UISceneConnectionOptions *)options {
    if (![scene isKindOfClass:UIWindowScene.class]) return;
    NSURL *cache = [NSFileManager.defaultManager URLsForDirectory:NSCachesDirectory
                                                        inDomains:NSUserDomainMask].firstObject;
    // Each scene has independent navigation state in the preview's private cache.
    NSString *file = [NSString stringWithFormat:@"reader-preview-v1-%@.dat", session.persistentIdentifier];
    BloodViewController *surface = [[BloodViewController alloc] initWithSnapshotURL:[cache URLByAppendingPathComponent:file]];
    UIViewController *root = [UIViewController new];
    root.view.backgroundColor = UIColor.blackColor;
    [root addChildViewController:surface];
    [root.view addSubview:surface.view];
    surface.view.translatesAutoresizingMaskIntoConstraints = NO;
    UILayoutGuide *inset = root.view.safeAreaLayoutGuide;
    [NSLayoutConstraint activateConstraints:@[
        [surface.view.topAnchor constraintEqualToAnchor:inset.topAnchor],
        [surface.view.bottomAnchor constraintEqualToAnchor:inset.bottomAnchor],
        [surface.view.leadingAnchor constraintEqualToAnchor:inset.leadingAnchor],
        [surface.view.trailingAnchor constraintEqualToAnchor:inset.trailingAnchor]
    ]];
    [surface didMoveToParentViewController:root];
    self.window = [[UIWindow alloc] initWithWindowScene:(UIWindowScene *)scene];
    self.window.rootViewController = root;
    [self.window makeKeyAndVisible];
}
@end

@interface LNReaderPreviewAppDelegate : UIResponder <UIApplicationDelegate>
@end
@implementation LNReaderPreviewAppDelegate
@end

int main(int argc, char *argv[]) {
    @autoreleasepool {
        if (blood_thread_enter() != 0) return 1;
        int result = UIApplicationMain(argc, argv, nil, NSStringFromClass(LNReaderPreviewAppDelegate.class));
        blood_thread_leave();
        return result;
    }
}
