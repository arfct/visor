// The glass tile behind the widget, from arfct/chronograph
// (apple/iOS/Widget/TransparentWidgetBackground.m). Keep the two in step.
//
// WidgetKit has no public way to ask for it: `containerBackground(.clear, for: .widget)` still sits
// on a white or dark platter. Flags on the descriptors the extension sends the system over XPC
// decide that, so this intercepts the reply and gives each descriptor the glass style.
//
// All of this is private API, looked up by name at runtime. When a name is missing, as it may be on
// a future iOS, nothing is hooked and the widget keeps the standard platter.

#import <Foundation/Foundation.h>
#import <objc/message.h>
#import <objc/runtime.h>

static NSString *const VisorExportedObjectClass =
    @"_TtCC9WidgetKit24WidgetExtensionXPCServer14ExportedObject";
static NSString *const VisorDescriptorFetchSelector = @"getAllCurrentDescriptorsWithCompletion:";
static NSString *const VisorWidgetDescriptorClass = @"CHSWidgetDescriptor";

/// Calls a private BOOL setter, if the object has it.
static void VisorSetBool(id object, NSString *setterName, BOOL value) {
  SEL setter = NSSelectorFromString(setterName);
  if (![object respondsToSelector:setter]) return;
  ((void (*)(id, SEL, BOOL))objc_msgSend)(object, setter, value);
}

/// Calls a private integer setter, if the object has it.
static void VisorSetInteger(id object, NSString *setterName, NSUInteger value) {
  SEL setter = NSSelectorFromString(setterName);
  if (![object respondsToSelector:setter]) return;
  ((void (*)(id, SEL, NSUInteger))objc_msgSend)(object, setter, value);
}

/// Replaces each widget descriptor with a glass copy while the fetch
/// result is decoded, so the rebuilt result carries the new flags.
@interface VisorGlassDescriptors : NSObject <NSKeyedUnarchiverDelegate>
@end

@implementation VisorGlassDescriptors

- (id)unarchiver:(NSKeyedUnarchiver *)unarchiver didDecodeObject:(id)object {
  Class descriptorClass = NSClassFromString(VisorWidgetDescriptorClass);
  if (descriptorClass == Nil || ![object isKindOfClass:descriptorClass]) return object;
  if (![object respondsToSelector:@selector(mutableCopyWithZone:)]) return object;

  id descriptor = [object mutableCopy];
  VisorSetBool(descriptor, @"setTransparent:", YES);
  VisorSetBool(descriptor, @"setBackgroundRemovable:", YES);
  // Lets the system tint text for legibility against the blur.
  VisorSetBool(descriptor, @"setSupportsVibrantContent:", YES);
  // 2 is the glass style, a blurred wallpaper tile; 1 would draw no tile.
  VisorSetInteger(descriptor, @"setPreferredBackgroundStyle:", 2);
  return descriptor;
}

@end

/// Round-trips the fetch result through a keyed archive, swapping descriptors
/// on the way back in. Any failure returns the original result unchanged.
static id VisorGlassFetchResult(id result) {
  if (result == nil) return result;

  NSError *error = nil;
  NSData *data = [NSKeyedArchiver archivedDataWithRootObject:result requiringSecureCoding:YES error:&error];
  if (data == nil) return result;

  NSKeyedUnarchiver *unarchiver = [[NSKeyedUnarchiver alloc] initForReadingFromData:data error:&error];
  if (unarchiver == nil) return result;

  VisorGlassDescriptors *substitutor = [VisorGlassDescriptors new];
  unarchiver.delegate = substitutor;
  id rebuilt = [unarchiver decodeObjectOfClass:[result class] forKey:NSKeyedArchiveRootObjectKey];
  [unarchiver finishDecoding];
  return rebuilt ?: result;
}

@interface VisorGlassWidgetBackground : NSObject
@end

@implementation VisorGlassWidgetBackground

+ (void)load {
  Class exportedObject = NSClassFromString(VisorExportedObjectClass);
  if (exportedObject == Nil) return;

  SEL selector = NSSelectorFromString(VisorDescriptorFetchSelector);
  Method method = class_getInstanceMethod(exportedObject, selector);
  if (method == NULL) return;

  typedef void (*FetchDescriptors)(id, SEL, void (^)(id));
  FetchDescriptors original = (FetchDescriptors)method_getImplementation(method);

  IMP replacement = imp_implementationWithBlock(^(id server, void (^completion)(id)) {
    original(server, selector, ^(id result) {
      completion(VisorGlassFetchResult(result));
    });
  });
  method_setImplementation(method, replacement);
}

@end
