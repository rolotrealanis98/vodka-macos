// Offline controls for VODKA DXIL converted by Metal Shader Converter without
// a global root signature. Inputs: 495c6013589afd60 and 5c9d6316a51968c5
// metallibs (in order), optionally an absolute path for a new GPU trace.
#import <Foundation/Foundation.h>
#import <Metal/Metal.h>

typedef struct { uint64_t address, texture, size; } Entry;

int main(int argc, char **argv) {
    @autoreleasepool {
        if (argc != 3 && argc != 4) return 2;
        id<MTLDevice> d = MTLCreateSystemDefaultDevice();
        id<MTLCommandQueue> q = [d newCommandQueue];
        NSError *err = nil;
        id<MTLComputePipelineState> ps[2];
        for (int i = 0; i < 2; i++) {
            NSURL *url = [NSURL fileURLWithPath:@(argv[i + 1])];
            id<MTLLibrary> lib = [d newLibraryWithURL:url error:&err];
            id<MTLFunction> fn = [lib newFunctionWithName:@"main"];
            if (!fn) { NSLog(@"%@", err); return 1; }
            ps[i] = [d newComputePipelineStateWithFunction:fn error:&err];
            if (!ps[i]) { NSLog(@"%@", err); return 1; }
        }
        id<MTLBuffer> data = [d newBufferWithLength:16384 options:MTLResourceStorageModeShared];
        id<MTLBuffer> args = [d newBufferWithLength:520 * 16 options:MTLResourceStorageModeShared];
        MTLTextureDescriptor *desc = [MTLTextureDescriptor
            textureBufferDescriptorWithPixelFormat:MTLPixelFormatR32Float width:256
            resourceOptions:MTLResourceStorageModeShared usage:MTLTextureUsageShaderRead|MTLTextureUsageShaderWrite];
        id<MTLTexture> tex = [data newTextureWithDescriptor:desc offset:0 bytesPerRow:1024];
        if (!q || !args || !tex) return 1;
        uint32_t *words = data.contents, *grid = args.contents;
        memset(words, 0, data.length);
        Entry table[33] = {};
        Entry typed = {data.gpuAddress, tex.gpuResourceID._impl, 1024};
        Entry constants = {data.gpuAddress + 1024, 0, 1024};
        NSArray *labels = @[@"shadow3", @"shadow520", @"resolveZero520", @"resolveEmpty520"];
        MTLCaptureManager *manager = MTLCaptureManager.sharedCaptureManager;
        for (int pass = 0; pass < 12 + (argc == 4); pass++) {
            if (pass == 12) {
                MTLCaptureDescriptor *cap = [MTLCaptureDescriptor new];
                cap.captureObject = d;
                cap.destination = MTLCaptureDestinationGPUTraceDocument;
                cap.outputURL = [NSURL fileURLWithPath:@(argv[3])];
                if (![manager startCaptureWithDescriptor:cap error:&err]) { NSLog(@"%@", err); return 1; }
            }
            for (int j = 0; j < 4; j++) {
                int k = (pass & 1) ? 3 - j : j;
                BOOL resolve = k >= 2;
                int count = k == 0 ? 3 : 520;
                memset(table, 0, sizeof(table));
                memset(words, 0, data.length);
                if (resolve) {
                    // Zero bin index and count: no lane reaches material resources.
                    table[4] = table[30] = constants;
                    table[6] = table[7] = typed;
                    for (int n = 0; n < count; n++) {
                        grid[4*n] = k == 3;
                        grid[4*n+1] = grid[4*n+2] = 1;
                        grid[4*n+3] = 0;
                    }
                } else {
                    words[4] = 9876 + pass;
                    words[5] = 123 + pass;
                    words[256+6] = 1;
                    words[256+34] = pass & 1;
                    table[0] = typed;
                    table[1] = (Entry){data.gpuAddress + 2048, 0, 256};
                    table[2] = (Entry){data.gpuAddress + 2304, 0, 256};
                    table[3] = table[4] = constants;
                }
                id<MTLCommandBuffer> cb = [q commandBuffer];
                id<MTLComputeCommandEncoder> e = [cb computeCommandEncoder];
                e.label = labels[k];
                [e setComputePipelineState:ps[resolve]];
                [e setBytes:table length:sizeof(table) atIndex:2];
                [e useResource:data usage:MTLResourceUsageRead|MTLResourceUsageWrite];
                [e useResource:tex usage:MTLResourceUsageRead];
                for (int n = 0; n < count; n++) {
                    if (resolve)
                        [e dispatchThreadgroupsWithIndirectBuffer:args indirectBufferOffset:16*n
                            threadsPerThreadgroup:MTLSizeMake(32,1,1)];
                    else
                        [e dispatchThreadgroups:MTLSizeMake(1,1,1) threadsPerThreadgroup:MTLSizeMake(1,1,1)];
                }
                [e endEncoding];
                [cb commit];
                [cb waitUntilCompleted];
                if (cb.status != MTLCommandBufferStatusCompleted) { NSLog(@"%@", cb.error); return 1; }
                if (resolve) {
                    for (int n = 0; n < 4096; n++) if (words[n]) return 1;
                } else if (words[512] != words[4] / (1 + (pass & 1)) || words[576] != words[5]) {
                    fprintf(stderr, "unexpected counts %u %u\n", words[512], words[576]);
                    return 1;
                }
                double us = (cb.GPUEndTime - cb.GPUStartTime) * 1e6;
                if (us <= 0) return 1;
                printf("%d %s %.3f us verified\n", pass, [labels[k] UTF8String], us);
            }
        }
        if (argc == 4) [manager stopCapture];
    }
    return 0;
}
