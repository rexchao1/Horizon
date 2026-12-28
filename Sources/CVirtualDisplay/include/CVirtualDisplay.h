#import <CoreGraphics/CoreGraphics.h>
#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// One virtual monitor. It exists exactly as long as this object does: WindowServer
/// removes it when the object is released or the process dies, however it dies.
@interface HZVirtualDisplay : NSObject

/// False when this macOS no longer has the private classes or selectors Horizon needs.
+ (BOOL)isSupported;

@property(nonatomic, readonly) CGDirectDisplayID displayID;

/// `sizes` are the resolutions macOS will offer, in points (NSSize values), the largest anywhere
/// in the list. With `hiDPI`, each is also offered with twice the pixels.
/// `terminated` runs on the main queue if WindowServer takes the display away.
- (nullable instancetype)initWithName:(NSString *)name
                               serial:(uint32_t)serial
                                sizes:(NSArray<NSValue *> *)sizes
                                hiDPI:(BOOL)hiDPI
                          refreshRate:(double)refreshRate
                           terminated:(void (^)(void))terminated
                                error:(NSError **)error;
- (instancetype)init NS_UNAVAILABLE;

/// Removes the display now instead of at dealloc.
- (void)invalidate;

@end

/// Marks Horizon's own displays so they are never mistaken for the glasses.
extern const uint32_t HZVirtualDisplayVendor;

NS_ASSUME_NONNULL_END
