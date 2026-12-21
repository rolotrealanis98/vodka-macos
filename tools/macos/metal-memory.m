// Standalone control for Metal GPU counter replay. Run with MTL_CAPTURE_ENABLED=1
// and a new absolute .gputrace path. Does not use Wine or the game.
#import <Foundation/Foundation.h>
#import <Metal/Metal.h>

static NSString *source =
    @"#include <metal_stdlib>\n"
    "using namespace metal;\n"
    "kernel void stream(device const uint4 *src [[buffer(0)]], device uint4 *dst [[buffer(1)]], uint i [[thread_position_in_grid]]) {\n"
    "    dst[i] = src[i];\n"
    "}\n"
    "kernel void chase(device const uint *src [[buffer(0)]], device uint *dst [[buffer(1)]], constant uint &mask [[buffer(2)]],\n"
    "                  uint i [[thread_position_in_grid]]) {\n"
    "    uint x = i;\n"
    "    for (uint j = 0; j < 64; ++j) x = src[x & mask];\n"
    "    dst[i] = x;\n"
    "}\n";

int main(int argc, char **argv) {
    @autoreleasepool {
        if (argc != 2 || argv[1][0] != '/') return 2;
        id<MTLDevice> device = MTLCreateSystemDefaultDevice();
        id<MTLCommandQueue> queue = [device newCommandQueue];
        NSError *error = nil;
        id<MTLLibrary> lib = [device newLibraryWithSource:source options:nil error:&error];
        if (!lib) { NSLog(@"%@", error); return 1; }
        id<MTLComputePipelineState> pipelines[2];
        for (int k = 0; k < 2; k++) {
            id<MTLFunction> f = [lib newFunctionWithName:k ? @"chase" : @"stream"];
            pipelines[k] = [device newComputePipelineStateWithFunction:f error:&error];
            if (!pipelines[k]) { NSLog(@"%@", error); return 1; }
        }
        const unsigned words = 1u << 26, chains = 1u << 19;
        id<MTLBuffer> src = [device newBufferWithLength:words * 4 options:MTLResourceStorageModeShared];
        id<MTLBuffer> dst = [device newBufferWithLength:words * 4 options:MTLResourceStorageModeShared];
        if (!src || !dst || !queue) return 1;
        uint32_t *in = src.contents, *out = dst.contents;
        // A full-period permutation for either power-of-two working set.
        for (unsigned i = 0; i < words; i++) in[i] = i * 1664525u + 1013904223u;
        MTLCaptureDescriptor *desc = [MTLCaptureDescriptor new];
        desc.captureObject = device;
        desc.destination = MTLCaptureDestinationGPUTraceDocument;
        desc.outputURL = [NSURL fileURLWithPath:@(argv[1])];
        MTLCaptureManager *manager = MTLCaptureManager.sharedCaptureManager;
        for (int pass = 0; pass < 3; pass++) {
            if (pass == 2 && ![manager startCaptureWithDescriptor:desc error:&error]) {
                NSLog(@"%@", error);
                return 1;
            }
            for (int k = 0; k < 3; k++) {
                unsigned mask = k == 1 ? 4095 : words - 1;
                id<MTLCommandBuffer> cmd = [queue commandBuffer];
                cmd.label = @[@"copy256MiB", @"lookup16KiB", @"lookup256MiB"][k];
                id<MTLComputeCommandEncoder> enc = [cmd computeCommandEncoder];
                enc.label = cmd.label;
                [enc setComputePipelineState:pipelines[k != 0]];
                [enc setBuffer:src offset:0 atIndex:0];
                [enc setBuffer:dst offset:0 atIndex:1];
                if (k) [enc setBytes:&mask length:sizeof(mask) atIndex:2];
                [enc dispatchThreads:MTLSizeMake(k ? chains : words / 4, 1, 1)
                    threadsPerThreadgroup:MTLSizeMake(256, 1, 1)];
                [enc endEncoding];
                [cmd commit];
                [cmd waitUntilCompleted];
                if (cmd.status != MTLCommandBufferStatusCompleted) { NSLog(@"%@", cmd.error); return 1; }
                double elapsed = cmd.GPUEndTime - cmd.GPUStartTime;
                if (elapsed <= 0) return 1;
                for (unsigned i = 0; i < (k ? chains : words); i += 4093) {
                    unsigned x = i;
                    for (int j = 0; j < (k ? 64 : 1); j++) x = in[x & mask];
                    if (out[i] != x) return 1;
                }
                printf("pass=%d %s %.3f ms, %.2f logical GB/s (sampled output verified)\n",
                       pass, cmd.label.UTF8String, elapsed * 1e3,
                       (k ? chains * 65.0 * 4 : words * 8.0) / elapsed / 1e9);
            }
        }
        [manager stopCapture];
    }
    return 0;
}
