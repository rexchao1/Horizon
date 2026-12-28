#import "CVirtualDisplay.h"
#import <QuartzCore/QuartzCore.h>

// Declared from the Objective-C runtime of macOS 27.0.1 (class_copyPropertyList and
// class_copyMethodList), not copied from another project. The classes are looked up by
// name, so a macOS without them is reported instead of failing to launch.
@interface CGVirtualDisplayDescriptor : NSObject
@property(nonatomic) uint32_t vendorID, productID, serialNum;
@property(nonatomic, strong) NSString *name;
@property(nonatomic) CGSize sizeInMillimeters;
@property(nonatomic) uint32_t maxPixelsWide, maxPixelsHigh;
@property(nonatomic) CGPoint redPrimary, greenPrimary, bluePrimary, whitePoint;
@property(nonatomic, strong) dispatch_queue_t queue;
@property(nonatomic, copy, nullable) void (^terminationHandler)(id, id);
@end

@interface CGVirtualDisplayMode : NSObject
- (instancetype)initWithWidth:(uint32_t)width height:(uint32_t)height refreshRate:(double)rate;
@end

@interface CGVirtualDisplaySettings : NSObject
@property(nonatomic, strong) NSArray *modes;
@property(nonatomic) uint32_t hiDPI;
@end

@interface CGVirtualDisplay : NSObject
@property(nonatomic, readonly) uint32_t displayID;
- (nullable instancetype)initWithDescriptor:(CGVirtualDisplayDescriptor *)descriptor;
- (BOOL)applySettings:(CGVirtualDisplaySettings *)settings;
@end

const uint32_t HZVirtualDisplayVendor = 0x485A; // "HZ"

static NSError *HZError(NSString *message) {
    return [NSError errorWithDomain:@"Horizon.VirtualDisplay" code:1 userInfo:@{NSLocalizedDescriptionKey : message}];
}

@implementation HZVirtualDisplay {
    CGVirtualDisplay *_display;
}

+ (BOOL)isSupported {
    Class display = NSClassFromString(@"CGVirtualDisplay");
    Class descriptor = NSClassFromString(@"CGVirtualDisplayDescriptor");
    Class settings = NSClassFromString(@"CGVirtualDisplaySettings");
    Class mode = NSClassFromString(@"CGVirtualDisplayMode");
    return [display instancesRespondToSelector:@selector(initWithDescriptor:)] &&
           [display instancesRespondToSelector:@selector(applySettings:)] &&
           [display instancesRespondToSelector:@selector(displayID)] &&
           [descriptor instancesRespondToSelector:@selector(setMaxPixelsWide:)] &&
           [descriptor instancesRespondToSelector:@selector(setSerialNum:)] &&
           [settings instancesRespondToSelector:@selector(setModes:)] &&
           [settings instancesRespondToSelector:@selector(setHiDPI:)] &&
           [mode instancesRespondToSelector:@selector(initWithWidth:height:refreshRate:)];
}

+ (NSString *)refusalForSizes:(NSArray<NSValue *> *)sizes hiDPI:(BOOL)hiDPI {
    if (sizes.count == 0) return @"No size.";
    NSSize first = sizes[0].sizeValue;
    // Only these beside it, and only of one shape: whether a mode is dropped depends on the others.
    static const struct { int width, height; } known[] = {
        {1440, 900}, {1680, 1050}, {1920, 1200}, {2560, 1600}, {2880, 900}, {3360, 1050}, {3840, 1200}, {5120, 1600}, {1920, 1080},
    };
    for (NSValue *value in sizes) {
        NSSize s = value.sizeValue;
        BOOL isKnown = NO;
        for (size_t i = 0; i < sizeof known / sizeof *known; i++) isKnown |= known[i].width == s.width && known[i].height == s.height;
        if (!isKnown) return [NSString stringWithFormat:@"%.0f x %.0f is not a size Horizon uses.", s.width, s.height];
        if (s.width * first.height != s.height * first.width) return @"Sizes of different shapes crash macOS.";
    }
    // Seen working as a monitor's size on a real Mac. Add one only after a live run in which macOS switched to it
    // from a first size that is already here.
    static const struct { int width, height; BOOL hiDPI, alone; } proven[] = {
        {1920, 1200, YES, NO}, {1680, 1050, YES, NO}, {3840, 1200, YES, NO}, {3360, 1050, YES, NO},
        {1920, 1200, NO, NO}, {1920, 1080, NO, YES},
    };
    for (size_t i = 0; i < sizeof proven / sizeof *proven; i++) {
        if (proven[i].width == first.width && proven[i].height == first.height && proven[i].hiDPI == hiDPI && (!proven[i].alone || sizes.count == 1)) return nil;
    }
    return [NSString stringWithFormat:@"%.0f x %.0f%@ has not been proven safe as the first size.", first.width, first.height, hiDPI ? @" at 2x" : @""];
}

- (instancetype)initWithName:(NSString *)name
                      serial:(uint32_t)serial
                       sizes:(NSArray<NSValue *> *)sizes
                       hiDPI:(BOOL)hiDPI
                refreshRates:(NSArray<NSNumber *> *)refreshRates
                  terminated:(void (^)(void))terminated
                       error:(NSError **)error {
    self = [super init];
    if (!self) return nil;
    NSString *refusal = [HZVirtualDisplay refusalForSizes:sizes hiDPI:hiDPI];
    for (NSNumber *rate in refreshRates) if (rate.intValue != 60 && rate.intValue != 90 && rate.intValue != 120) refusal = @"Unknown refresh rate.";
    if (refreshRates.count == 0) refusal = @"No refresh rate.";
    if (refusal) {
        if (error) *error = HZError([@"Horizon did not ask macOS for this monitor: " stringByAppendingString:refusal]);
        return nil;
    }
    if (![HZVirtualDisplay isSupported]) {
        if (error) *error = HZError(@"This version of macOS does not offer virtual displays to Horizon.");
        return nil;
    }
    @try {
        uint32_t scale = hiDPI ? 2 : 1, width = 0, height = 0;
        NSMutableArray *modes = [NSMutableArray array];
        for (NSValue *value in sizes) {
            NSSize s = value.sizeValue;
            width = MAX(width, (uint32_t)s.width);
            height = MAX(height, (uint32_t)s.height);
            for (NSNumber *rate in refreshRates) {
                [modes addObject:[[NSClassFromString(@"CGVirtualDisplayMode") alloc] initWithWidth:(uint32_t)s.width
                                                                                           height:(uint32_t)s.height
                                                                                      refreshRate:rate.doubleValue]];
            }
        }
        CGVirtualDisplayDescriptor *descriptor = [[NSClassFromString(@"CGVirtualDisplayDescriptor") alloc] init];
        descriptor.name = name;
        descriptor.vendorID = HZVirtualDisplayVendor;
        descriptor.productID = hiDPI ? 2 : 1;
        // A stable serial lets macOS treat slot N as the same monitor every time.
        descriptor.serialNum = serial;
        descriptor.maxPixelsWide = width * scale;
        descriptor.maxPixelsHigh = height * scale;
        // As high as a 27-inch 16:10 desk monitor, whatever its resolution.
        descriptor.sizeInMillimeters = CGSizeMake(round(364.0 * width / height), 364);
        // sRGB primaries: capture and compositing stay in one colour space.
        descriptor.redPrimary = CGPointMake(0.640, 0.330);
        descriptor.greenPrimary = CGPointMake(0.300, 0.600);
        descriptor.bluePrimary = CGPointMake(0.150, 0.060);
        descriptor.whitePoint = CGPointMake(0.3127, 0.3290);
        descriptor.queue = dispatch_get_main_queue();
        descriptor.terminationHandler = ^(id a, id b) { terminated(); };

        CFTimeInterval began = CACurrentMediaTime();
        _display = [[NSClassFromString(@"CGVirtualDisplay") alloc] initWithDescriptor:descriptor];
        if (!_display) {
            if (error) *error = HZError(@"macOS refused to create a virtual display.");
            return nil;
        }
        CFTimeInterval created = CACurrentMediaTime();
        CGVirtualDisplaySettings *settings = [[NSClassFromString(@"CGVirtualDisplaySettings") alloc] init];
        settings.hiDPI = hiDPI ? 1 : 0;
        settings.modes = modes;
        if (![_display applySettings:settings]) {
            _display = nil;
            if (error) *error = HZError(@"macOS refused the virtual display's resolution.");
            return nil;
        }
        _displayID = _display.displayID;
        _createSeconds = created - began;
        _applySeconds = CACurrentMediaTime() - created;
    } @catch (NSException *exception) {
        _display = nil;
        if (error) *error = HZError([NSString stringWithFormat:@"Virtual display failed: %@", exception.reason]);
        return nil;
    }
    return self;
}

- (void)invalidate {
    _display = nil;
}

@end
