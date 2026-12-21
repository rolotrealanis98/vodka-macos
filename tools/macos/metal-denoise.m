// Controlled 1080p tile-order comparison for the converted 0ea6fac38d096770
// kernel. Synthetic depth, tile map and packed masks; no game data embedded.
#import <Foundation/Foundation.h>
#import <Metal/Metal.h>

enum { W = 1920, H = 1080, X = W/8, Y = H/8, N = X*Y };
typedef struct { uint64_t address, texture, size; } Entry;

int main(int argc, char **argv) {
    @autoreleasepool {
        if (argc != 2 && argc != 3) return 2;
        const int passes = argc == 3 ? 10 : 42;
        const int repeats = argc == 3 ? 1 : 8;
        NSError *err = nil;
        id<MTLDevice> d = MTLCreateSystemDefaultDevice();
        id<MTLCommandQueue> q = [d newCommandQueue];
        id<MTLLibrary> lib = [d newLibraryWithURL:[NSURL fileURLWithPath:@(argv[1])] error:&err];
        id<MTLFunction> fn = [lib newFunctionWithName:@"main"];
        if (!fn) { NSLog(@"%@", err); return 1; }
        id<MTLComputePipelineState> ps = [d newComputePipelineStateWithFunction:fn error:&err];
        if (!ps || ps.threadExecutionWidth != 32) { NSLog(@"%@", err); return 1; }
        id<MTLBuffer> records = [d newBufferWithLength:N*12 options:MTLResourceStorageModeShared];
        id<MTLBuffer> cb = [d newBufferWithLength:1024 options:MTLResourceStorageModeShared];
        if (!q || !records || !cb) return 1;
        uint32_t *c = cb.contents, *r = records.contents;
        c[20] = X;
        c[34] = 1; // two 4-bit masks per texel
        Entry table[7] = {};
        table[1] = (Entry){records.gpuAddress, 0, records.length};
        table[5] = table[6] = (Entry){cb.gpuAddress, 0, cb.length};
        id<MTLTexture> t[5];
        uint32_t *pixels = calloc(W*H, 4);
        if (!pixels) return 1;
        for (int i = 0; i <= 4; i++) {
            if (i == 1) continue;
            int w = i == 0 ? W : i == 2 ? X+2 : W/2;
            int h = i == 2 ? Y+2 : H;
            MTLTextureDescriptor *desc = [MTLTextureDescriptor
                texture2DDescriptorWithPixelFormat:i == 0 || i == 4 ? MTLPixelFormatR32Float : MTLPixelFormatR32Uint
                width:w height:h mipmapped:NO];
            desc.usage = MTLTextureUsageShaderRead|MTLTextureUsageShaderWrite;
            desc.storageMode = MTLStorageModeShared;
            t[i] = [d newTextureWithDescriptor:desc];
            if (!t[i]) return 1;
            table[i].texture = t[i].gpuResourceID._impl;
            for (int y = 0; y < h; y++) for (int x = 0; x < w; x++) {
                uint32_t v = 0x3f000000u + ((x + y) << 9);
                if (i == 2) v = x && y && x <= X && y <= Y ? 256 + (y-1)*X+x-1 : UINT32_MAX;
                if (i == 3) v = (x*13 + y*7) & 255;
                pixels[y*w+x] = v;
            }
            [t[i] replaceRegion:MTLRegionMake2D(0,0,w,h) mipmapLevel:0 withBytes:pixels bytesPerRow:w*4];
        }
        MTLCaptureManager *m = MTLCaptureManager.sharedCaptureManager;
        NSData *reference = nil;
        MTLRegion rect = MTLRegionMake2D(0,0,W/2,H);
        for (int pass = 0; pass < passes + (argc == 3); pass++) {
            if (pass == passes) {
                MTLCaptureDescriptor *cap = [MTLCaptureDescriptor new];
                cap.captureObject = d;
                cap.destination = MTLCaptureDestinationGPUTraceDocument;
                cap.outputURL = [NSURL fileURLWithPath:@(argv[2])];
                if (![m startCaptureWithDescriptor:cap error:&err]) { NSLog(@"%@", err); return 1; }
            }
            for (int k = 0; k < 2; k++) {
                BOOL scattered = k ^ (pass & 1);
                for (unsigned j = 0; j < N; j++) {
                    unsigned n = scattered ? j*7919 % N : j;
                    unsigned x = n%X, y = n/X;
                    r[3*j] = x+1 + ((y+1)<<14);
                    r[3*j+1] = x | (y<<16);
                    r[3*j+2] = 0;
                }
                memset(pixels, 0xff, W*H*2);
                [t[4] replaceRegion:rect mipmapLevel:0 withBytes:pixels bytesPerRow:W*2];
                id<MTLCommandBuffer> cmd = [q commandBuffer];
                id<MTLComputeCommandEncoder> e = [cmd computeCommandEncoder];
                e.label = scattered ? @"scattered" : @"raster";
                [e setComputePipelineState:ps];
                [e setBytes:table length:sizeof(table) atIndex:2];
                [e useResource:records usage:MTLResourceUsageRead];
                [e useResource:cb usage:MTLResourceUsageRead];
                for (int i = 0; i <= 4; i++) if (i != 1)
                    [e useResource:t[i] usage:i == 4 ? MTLResourceUsageWrite : MTLResourceUsageRead];
                for (int n = 0; n < repeats; n++)
                    [e dispatchThreadgroups:MTLSizeMake(N,1,1) threadsPerThreadgroup:MTLSizeMake(64,1,1)];
                [e endEncoding];
                [cmd commit];
                [cmd waitUntilCompleted];
                if (cmd.status != MTLCommandBufferStatusCompleted) { NSLog(@"%@", cmd.error); return 1; }
                [t[4] getBytes:pixels bytesPerRow:W*2 fromRegion:rect mipmapLevel:0];
                unsigned changed = 0, different = 0;
                for (unsigned i = 0; i < W*H/2; i++) {
                    changed += pixels[i] != UINT32_MAX;
                    different += pixels[i] != pixels[0];
                }
                printf("%d %s %.3f us written=%u distinct_from_first=%u\n", pass,
                    scattered ? "scattered" : "raster", (cmd.GPUEndTime-cmd.GPUStartTime)*1e6/repeats, changed, different);
                if (changed != W*H/2 || !different) return 1;
                if (!reference) reference = [NSData dataWithBytes:pixels length:W*H*2];
                if (memcmp(reference.bytes, pixels, reference.length)) return 1;
            }
        }
        if (argc == 3) [m stopCapture];
        free(pixels);
        puts("All packed outputs identical");
    }
}
