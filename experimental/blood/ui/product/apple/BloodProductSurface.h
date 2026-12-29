#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

/// Main-thread native platform adapter for one Blood product list or tab surface.
/// Swift owns the projection, navigation actions, and authorized cover pipeline.
@interface LNRBloodProductSurface : UIView
@property(nonatomic, copy, nullable) void (^actionHandler)(uint32_t kind, uint64_t rowID);
@property(nonatomic, copy, nullable) void (^failureHandler)(void);
@property(nonatomic) BOOL holdForOptions;
- (BOOL)applyProjection:(NSData *)data NS_SWIFT_NAME(applyProjection(_:));
- (BOOL)applyArtwork:(nullable UIImage *)image rowID:(uint64_t)rowID NS_SWIFT_NAME(applyArtwork(_:rowID:));
- (void)shutdown;
@end

NS_ASSUME_NONNULL_END
