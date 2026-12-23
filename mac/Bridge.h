#import <Foundation/Foundation.h>
#import <IOKit/IOKitLib.h>
// Apple Silicon'da monitöre DDC/CI göndermek için kullanılan (belgelenmemiş) IOKit çağrıları.
extern CFTypeRef _Nullable IOAVServiceCreateWithService(CFAllocatorRef _Nullable a, io_service_t s) CF_RETURNS_RETAINED;
extern IOReturn IOAVServiceCopyEDID(CFTypeRef _Nonnull s, CFDataRef _Nullable * _Nonnull CF_RETURNS_RETAINED edid);
extern IOReturn IOAVServiceReadI2C(CFTypeRef _Nonnull s, uint32_t chip, uint32_t offset, void * _Nonnull buf, uint32_t size);
extern IOReturn IOAVServiceWriteI2C(CFTypeRef _Nonnull s, uint32_t chip, uint32_t offset, void * _Nonnull buf, uint32_t size);
