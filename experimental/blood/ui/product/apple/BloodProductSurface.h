#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

/// Main-thread UIKit/Metal adapter for one retained Blood product scene.
/// Blood owns ordinary layout, routing and input intent; the host owns platform I/O.
@interface LNRBloodProductSurface : UIView
@property(nonatomic, copy, nullable) void (^actionHandler)(uint32_t kind, uint64_t rowID);
@property(nonatomic, copy, nullable) void (^failureHandler)(void);
@property(nonatomic, copy, nullable) void (^commandHandler)(NSData *command);
- (BOOL)applyTopic:(NSString *)topic data:(NSData *)data NS_SWIFT_NAME(applyTopic(_:data:));
@property(nonatomic) BOOL holdForOptions;
- (BOOL)applyArtwork:(nullable UIImage *)image rowID:(uint64_t)rowID NS_SWIFT_NAME(applyArtwork(_:rowID:));
- (void)shutdown;
@end

NS_ASSUME_NONNULL_END
