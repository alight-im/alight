#import "kira_mac_glass.h"
#import <AppKit/AppKit.h>
#import <QuartzCore/QuartzCore.h>
#import <Metal/Metal.h>
#import <CoreImage/CoreImage.h>
#import <objc/runtime.h>
#import <objc/message.h>
#import <math.h>
#import <simd/simd.h>

static NSString * const shaderSource =
    @"#include <metal_stdlib>\n"
    @"using namespace metal;\n"
    @"struct P {float2 sz;float radius;float bend;float sidebar;float top;};\n"
    @"float sdfBox(float2 p,float2 c,float2 extents,float radius){\n"
    @" float2 q=abs(p-c)-extents+radius;\n"
    @" return length(max(q,0.0f))+min(max(q.x,q.y),0.0f)-radius;\n"
    @"}\n"
    @"float chromeDistance(float2 xy,constant P &p){\n"
    @" float2 topHalf=float2(p.sz.x*0.5f,p.top*0.5f);\n"
    @" float2 sideHalf=float2(p.sidebar*0.5f,p.sz.y*0.5f);\n"
    @" return min(sdfBox(xy,topHalf,topHalf,0.0f),sdfBox(xy,sideHalf,sideHalf,0.0f));\n"
    @"}\n"
    @"kernel void glassMap(texture2d<float,access::write> out [[texture(0)]],constant P &p [[buffer(0)]],uint2 id [[thread_position_in_grid]]){\n"
    @" if(id.x>=out.get_width()||id.y>=out.get_height())return;\n"
    @" float2 xy=float2(id)+0.5f;\n"
    @" if(p.sidebar>0.5f&&p.top>0.5f)xy.y=p.sz.y-xy.y;\n"
    @" float d;float2 n;\n"
    @" if(p.sidebar>0.5f&&p.top>0.5f){\n"
    @"  d=chromeDistance(xy,p);\n"
    @"  float2 grad=float2(chromeDistance(xy+float2(1,0),p)-chromeDistance(xy-float2(1,0),p),\n"
    @"   chromeDistance(xy+float2(0,1),p)-chromeDistance(xy-float2(0,1),p));\n"
    @"  n=normalize(grad+float2(0.00001f));\n"
    @" }else{\n"
    @"  float2 pt=xy-p.sz*0.5f;\n"
    @"  float radius=clamp(p.radius,0.0f,min(p.sz.x,p.sz.y)*0.5f);\n"
    @"  float2 q=abs(pt)-p.sz*0.5f+radius;\n"
    @"  d=length(max(q,0.0f))+min(max(q.x,q.y),0.0f)-radius;\n"
    @"  n=(q.x>q.y)?float2(sign(pt.x),0):float2(0,sign(pt.y));\n"
    @"  if(q.x>0||q.y>0)n=sign(pt)*normalize(max(q,0.0f)+0.0001f);\n"
    @" }\n"
    @" float reach=clamp(min(p.sz.x,p.sz.y)*0.22f,5.0f,36.0f);\n"
    @" float edge=exp(-pow(d/reach,2.0f)*2.0f);\n"
    @" float2 delta=n*(edge*0.38f-clamp(-d/(reach*1.6f),0.0f,1.0f)*0.055f)*p.bend;\n"
    @" float2 uv=clamp(0.5f+delta,0.0f,1.0f);\n"
    @" out.write(float4(uv.x,uv.y,edge,1.0f),id);\n"
    @"}\n";

@interface KGCell : NSObject {
@public
 CALayer *surface, *backdrop, *tint, *rim;
 CGImageRef image;
 int imageW,imageH;
 double imageRadius,imageBend,imageSidebar,imageTop;
}
@end
@implementation KGCell
- (void)dealloc {
 [surface removeFromSuperlayer];
 if(image) CGImageRelease(image);
 [super dealloc];
}
@end
@interface KGState : NSObject {
@public
 NSView *host;
 NSMutableArray *cells;
 KGCell *chrome;
 NSVisualEffectView *chromeEffect; // Owned by the NSWindow content view.
 double chromeLeadingWidth, chromeToolbarHeight;
 id<MTLDevice> device;
 id<MTLCommandQueue> queue;
 id<MTLComputePipelineState> pipeline;
 CIContext *ci;
 double height;
 NSUInteger used;
}
@end
@implementation KGState
- (void)dealloc {
 [cells release];
 [chrome release];
 [queue release];
 [pipeline release];
 [ci release];
 [super dealloc];
}
@end
// Resolve ObjC class messages through objc_msgSend explicitly. Apple's
// newer class-selector stubs are not supported by KLF's bundled ld64.lld.
static id kiraClassSend0(const char *cls, const char *sel) {
 return ((id (*)(id, SEL))objc_msgSend)(objc_getClass(cls), sel_registerName(sel));
}
static id kiraNumber(double value) {
 return ((id (*)(id, SEL, double))objc_msgSend)(objc_getClass("NSNumber"),
     sel_registerName("numberWithDouble:"), value);
}
static id kiraArray(id value) {
 return ((id (*)(id, SEL, id))objc_msgSend)(objc_getClass("NSArray"),
     sel_registerName("arrayWithObject:"), value);
}
static id kiraDictionary(id value, id key) {
 return ((id (*)(id, SEL, id, id))objc_msgSend)(objc_getClass("NSDictionary"),
     sel_registerName("dictionaryWithObject:forKey:"), value, key);
}
static BOOL kiraOnMainThread(void) {
 return ((BOOL (*)(id, SEL))objc_msgSend)(objc_getClass("NSThread"),
     sel_registerName("isMainThread"));
}
static void kiraTransactionBegin(void) {
 ((void (*)(id, SEL))objc_msgSend)(objc_getClass("CATransaction"),
     sel_registerName("begin"));
 ((void (*)(id, SEL, BOOL))objc_msgSend)(objc_getClass("CATransaction"),
     sel_registerName("setDisableActions:"), YES);
}
static void kiraTransactionCommit(void) {
 ((void (*)(id, SEL))objc_msgSend)(objc_getClass("CATransaction"),
     sel_registerName("commit"));
}
static id kiraPointValue(NSPoint point) {
 return ((id (*)(id,SEL,NSPoint))objc_msgSend)(objc_getClass("NSValue"),
     sel_registerName("valueWithPoint:"),point);
}
static MTLTextureDescriptor *kiraTextureDescriptor(int width, int height) {
 return ((id (*)(id,SEL,NSUInteger,NSUInteger,NSUInteger,BOOL))objc_msgSend)(
     objc_getClass("MTLTextureDescriptor"),
     sel_registerName("texture2DDescriptorWithPixelFormat:width:height:mipmapped:"),
     MTLPixelFormatBGRA8Unorm, (NSUInteger)width, (NSUInteger)height, NO);
}
static id kiraContext(id device) {
 return ((id (*)(id,SEL,id,id))objc_msgSend)(objc_getClass("CIContext"),
     sel_registerName("contextWithMTLDevice:options:"), device,
     kiraDictionary((id)kCFBooleanFalse, kCIContextCacheIntermediates));
}
static char association;
static KGState *active;
static BOOL configureChrome(KGState *state);
static void updateEffectMap(KGState *state);
// Locate the CALayer that owns the actual WindowServer sampling layer,
// not NSVisualEffectView's outer NSViewBackingLayer.
static CALayer *materialBackdropContainer(CALayer *layer) {
 Class backdropClass=NSClassFromString(@"CABackdropLayer");
 if(!layer||!backdropClass)return nil;
 for(CALayer *child in layer.sublayers) {
  if([child isKindOfClass:backdropClass]) return layer;
  CALayer *container=materialBackdropContainer(child);
  if(container)return container;
 }
 return nil;
}

static void inspectMaterialLayer(CALayer *layer, int depth, int *backdrops) {
 if(!layer || depth>5) return;
 const char *name=object_getClassName(layer);
 if(strstr(name,"CABackdropLayer"))(*backdrops)++;
 fprintf(stderr,"MATERIAL_LAYER: depth=%d cls=%s hidden=%d opacity=%0.2f bounds=%0.0fx%0.0f filters=%s bgFilters=%s\\n",
         depth,name,layer.hidden,layer.opacity,layer.bounds.size.width,layer.bounds.size.height,
         [[layer.filters description] UTF8String],[[layer.backgroundFilters description] UTF8String]);
 for(CALayer *child in layer.sublayers)inspectMaterialLayer(child,depth+1,backdrops);
}
static void inspectGlassWindow(KGState *state, NSWindow *window) {
 if(!getenv("KIRA_MAC_GLASS_DEBUG"))return;
 NSVisualEffectView *effect=state->chromeEffect;
 if(!effect)return;
 int backdrops=0;
 fprintf(stderr,"MATERIAL_STATE: appActive=%d windowKey=%d windowMain=%d effectHidden=%d state=%ld material=%ld blending=%ld filtersCount=%lu\\n",
  NSApp.isActive,window.isKeyWindow,window.isMainWindow,effect.hidden,
  (long)effect.state,(long)effect.material,(long)effect.blendingMode,
  (unsigned long)effect.layer.filters.count);
 inspectMaterialLayer(effect.layer,0,&backdrops);
 fprintf(stderr,"MATERIAL_RESULT: CABackdropLayer=%d\\n",backdrops);
}

static id makeFilter(NSString *name) {
 Class c=NSClassFromString(@"CAFilter");
 return c?((id (*)(id,SEL,id))objc_msgSend)(c,sel_registerName("filterWithType:"),name):nil;
}
void kira_mac_glass_attach(void *windowPtr,void *hostPtr) {
 @autoreleasepool {
  NSWindow *window=(NSWindow *)windowPtr;
  NSView *host=(NSView *)hostPtr;
  if(!window||!host)return;
  KGState *state=(KGState *)kiraClassSend0("KGState", "new");
  state->host=host;
  state->cells=kiraClassSend0("NSMutableArray", "new");
  state->device=MTLCreateSystemDefaultDevice();
  state->queue=[state->device newCommandQueue];
  NSError *error=nil;
  id<MTLLibrary> library=[state->device newLibraryWithSource:shaderSource options:nil error:&error];
  id<MTLFunction> function=library?[library newFunctionWithName:@"glassMap"]:nil;
  if(function) {
    state->pipeline=[state->device newComputePipelineStateWithFunction:function error:&error];
  } else if(getenv("KIRA_MAC_GLASS_DEBUG")) {
    NSLog(@"KiraUI glass Metal library failed: %@",error);
  }
  // Persist across the attach autorelease pool; map generation runs on later frames.
  state->ci=[kiraContext(state->device) retain];
  if(error)NSLog(@"KiraUI glass Metal: %@",error);
  objc_setAssociatedObject(window,&association,state,OBJC_ASSOCIATION_RETAIN_NONATOMIC);
  [state release];
 }
}
int32_t kira_mac_glass_begin(double height) {
 @autoreleasepool {
  if(!kiraOnMainThread())return 0;
  NSWindow *window = [NSApp mainWindow] ?: [NSApp keyWindow];
  KGState *state=objc_getAssociatedObject(window,&association);
  if(!state||!state->pipeline||!state->host.layer)return 0;
  active=state;state->used=0;state->height=height;
  static unsigned int inspectedFrames = 0;
  if(inspectedFrames == 0 || inspectedFrames == 10 || inspectedFrames == 120) inspectGlassWindow(state,window);
  inspectedFrames++;

  // A stable chrome bitmap/filter tree is cached across frames. Regenerate
  // only after a host resize, not at the animation frame rate.
  if (state->chrome) {
    NSSize size = state->host.bounds.size;
    if (fabs(size.width - state->chrome->imageW) > 0.5 ||
        fabs(size.height - state->chrome->imageH) > 0.5) {
      if(configureChrome(state)) updateEffectMap(state);
    }
  }
  if(state->chromeEffect && getenv("KIRA_GLASS_ENABLE_CHROME_DISPLACEMENT")) {
    CALayer *container=materialBackdropContainer(state->chromeEffect.layer);
    if(container && container.filters.count==0)updateEffectMap(state);
  }
  return 1;
 }
}
static KGCell *cellAt(KGState *state,NSUInteger index) {
 if(index<state->cells.count)return [state->cells objectAtIndex:index];
 KGCell *cell=(KGCell *)kiraClassSend0("KGCell", "new");
 cell->surface=kiraClassSend0("CALayer", "layer");cell->surface.masksToBounds=YES;cell->surface.allowsGroupOpacity=NO;
 cell->backdrop=[NSClassFromString(@"CABackdropLayer") layer];
 [cell->backdrop setValue:@YES forKey:@"enabled"];
 [cell->backdrop setValue:@YES forKey:@"windowServerAware"];
 [cell->backdrop setValue:@YES forKey:@"allowsInPlaceFiltering"];
 [cell->backdrop setValue:kiraNumber(0.75) forKey:@"scale"];
 [cell->backdrop setValue:kiraNumber(32) forKey:@"marginWidth"];
 cell->tint=kiraClassSend0("CALayer", "layer");cell->rim=kiraClassSend0("CALayer", "layer");
 [cell->surface addSublayer:cell->backdrop];
 [cell->surface addSublayer:cell->tint];
 [cell->surface addSublayer:cell->rim];
 [state->host.layer addSublayer:cell->surface];
 [state->cells addObject:cell];
 [cell release];
 return [state->cells lastObject];
}
static BOOL updateMap(KGState *s,KGCell *c,double width,double height,double radius,double bend,double sidebar,double top) {
 int w=(int)ceil(width),h=(int)ceil(height);
 if(w<2||h<2||w>4096||h>4096)return NO;
 if(c->image&&c->imageW==w&&c->imageH==h&&fabs(c->imageRadius-radius)<0.05&&fabs(c->imageBend-bend)<0.05
    &&fabs(c->imageSidebar-sidebar)<0.05&&fabs(c->imageTop-top)<0.05)return YES;
 MTLTextureDescriptor *d=kiraTextureDescriptor(w,h);
 d.storageMode=MTLStorageModePrivate;d.usage=MTLTextureUsageShaderRead|MTLTextureUsageShaderWrite;
 id<MTLTexture> t=[s->device newTextureWithDescriptor:d];
 id<MTLCommandBuffer> cmd=[s->queue commandBuffer];
 id<MTLComputeCommandEncoder> enc=[cmd computeCommandEncoder];
 if(!enc||!t)return NO;
 struct { simd_float2 sz;float radius,bend,sidebar,top; } p={
  {(float)w,(float)h},(float)radius,(float)bend,(float)sidebar,(float)top
 };
 [enc setComputePipelineState:s->pipeline];[enc setTexture:t atIndex:0];
 [enc setBytes:&p length:sizeof(p) atIndex:0];
 [enc dispatchThreads:MTLSizeMake(w,h,1) threadsPerThreadgroup:MTLSizeMake(16,16,1)];
 [enc endEncoding];[cmd commit];[cmd waitUntilCompleted];
 if(cmd.status!=MTLCommandBufferStatusCompleted)return NO;
 CIImage *ci=[[CIImage alloc]initWithMTLTexture:t options:kiraDictionary(kiraClassSend0("NSNull", "null"), kCIImageColorSpace)];
 CGImageRef img=ci?[s->ci createCGImage:ci fromRect:CGRectMake(0,0,w,h)]:NULL;
 [ci release];
 [t release];
 if(!img)return NO;
 if(c->image)CGImageRelease(c->image);
 c->image=img;c->imageW=w;c->imageH=h;c->imageRadius=radius;c->imageBend=bend;c->imageSidebar=sidebar;c->imageTop=top;
 return YES;
}
// The unified toolbar and the leading navigation column are real transparent
// cutouts in the Metal drawable. Keep one backdrop below that drawable rather
// than applying independent blur layers to the toolbar and sidebar. The GPU's
// destination-out cuts determine which portions of this layer are visible.
static BOOL configureChrome(KGState *state) {
 KGCell *cell=state->chrome;
 if (!cell || !state->pipeline || !state->host.layer) return NO;
 NSSize size=state->host.bounds.size;
 double w=size.width, h=size.height;
 if(w<4 || h<4 || w>4096 || h>4096) return NO;
 const double radius=18.0;
 const double bend=0.92;
 if (!updateMap(state,cell,w,h,radius,bend,state->chromeLeadingWidth,state->chromeToolbarHeight)) return NO;
 id gaussian=makeFilter(@"gaussianBlur");
 id displacement=makeFilter(@"displacementMap");
 if(!gaussian || !displacement)return NO;
 [gaussian setValue:kiraNumber(19.0) forKey:@"inputRadius"];
 [gaussian setValue:(id)kCFBooleanFalse forKey:@"inputHardEdges"];
 [displacement setValue:(id)cell->image forKey:@"inputMaskImage"];
 [displacement setValue:kiraNumber(-52.0) forKey:@"inputAmount"];
 [displacement setValue:kiraPointValue(NSMakePoint(0.5,0.5)) forKey:@"inputOffset"];
 kiraTransactionBegin();
 cell->surface.hidden=NO;
 cell->surface.frame=CGRectMake(0,0,w,h);
 cell->surface.masksToBounds=YES;
 cell->backdrop.frame=cell->surface.bounds;
 cell->backdrop.masksToBounds=YES;
 cell->backdrop.filters=kiraArray(gaussian);
 cell->tint.hidden=YES;
 cell->rim.hidden=YES;
 cell->surface.filters=kiraArray(displacement);
 kiraTransactionCommit();
 return YES;
}

// CABackdropLayer alone can fail to produce a visible sampling surface below
// a transparent CAMetalLayer on some WindowServer configurations. Preserve
// NSVisualEffectView as the compositor's reliable blur source and put the
// Metal-generated distortion map on its backing layer. The separate
// CABackdropLayer remains available for individual lens surfaces.
static void updateEffectMap(KGState *state) {
 if(!getenv("KIRA_GLASS_ENABLE_CHROME_DISPLACEMENT"))return;
 if(!state->chromeEffect || !state->chrome || !state->chrome->image)return;
 CALayer *container=materialBackdropContainer(state->chromeEffect.layer);
 if(!container) {
  if(getenv("KIRA_MAC_GLASS_DEBUG"))
   fprintf(stderr,"NATIVE_GLASS_FILTER: no CABackdropLayer in AppKit material\\n");
  return;
 }
 id displacement=makeFilter(@"displacementMap");
 if(!displacement)return;
 [displacement setValue:(id)state->chrome->image forKey:@"inputMaskImage"];
 [displacement setValue:kiraNumber(-70.0) forKey:@"inputAmount"];
 [displacement setValue:kiraPointValue(NSMakePoint(0.5,0.5)) forKey:@"inputOffset"];
 kiraTransactionBegin();
 container.filters=kiraArray(displacement);
 kiraTransactionCommit();
 if(getenv("KIRA_MAC_GLASS_DEBUG"))
  fprintf(stderr,"NATIVE_GLASS_FILTER: target=%s map=%dx%d leading=%.1f top=%.1f enabled=%d\\n",
   object_getClassName(container),state->chrome->imageW,state->chrome->imageH,
   state->chromeLeadingWidth,state->chromeToolbarHeight,container.filters.count>0);
}

void kira_mac_glass_chrome_geometry(double leadingWidth,double toolbarHeight) {
 @autoreleasepool {
  if(!kiraOnMainThread())return;
  NSWindow *window=[NSApp mainWindow]?:[NSApp keyWindow];
  KGState *state=objc_getAssociatedObject(window,&association);
  if(!state||!state->chrome)return;
  if(!isfinite(leadingWidth)||!isfinite(toolbarHeight))return;
  double w=fmax(0.0,fmin(leadingWidth,state->host.bounds.size.width));
  double t=fmax(0.0,fmin(toolbarHeight,state->host.bounds.size.height));
  if(fabs(w-state->chromeLeadingWidth)<0.1&&fabs(t-state->chromeToolbarHeight)<0.1)return;
  state->chromeLeadingWidth=w;
  state->chromeToolbarHeight=t;
  if(configureChrome(state))updateEffectMap(state);
 }
}

int32_t kira_mac_glass_chrome_enable(void *windowPtr) {
 @autoreleasepool {
  if (!kiraOnMainThread() || !windowPtr) return 0;
  NSWindow *window=(NSWindow *)windowPtr;
  KGState *state=objc_getAssociatedObject(window,&association);
  if(!state || !state->pipeline || !state->host.layer) return 0;
  NSVisualEffectView *effect=nil;
  for(NSView *view in window.contentView.subviews) {
   if([view isKindOfClass:(Class)objc_getClass("NSVisualEffectView")]) { effect=(NSVisualEffectView *)view; break; }
  }
  if(!effect) return 0;
  if(state->chrome) return 1;
  KGCell *cell=cellAt(state, state->cells.count);
  [cell retain];
  [state->cells removeLastObject];
  state->chrome=cell;
  [state->host.layer insertSublayer:cell->surface atIndex:0];
  if(!configureChrome(state)) {
   [cell->surface removeFromSuperlayer];
   [cell release];
   state->chrome=nil;
   return 0;
  }
  // Retain a *visible* blur fallback rather than hiding the only working
  // backdrop. AppKit's behind-window material has the correct source pixels.
  // Use the same generated map for a displacement filter on its CA layer.
  [effect setState:NSVisualEffectStateActive];
  [effect setWantsLayer:YES];
  state->chromeEffect=effect;
  updateEffectMap(state);
  // A translucent background must never vanish if private CA filtering fails.
  cell->surface.hidden=YES;
  effect.hidden=NO;
  if(getenv("KIRA_MAC_GLASS_DEBUG"))
   fprintf(stderr,"NATIVE_GLASS_CHROME: visual-effect blur visible, Metal displacement filter=%d, width=%.0f height=%.0f\n",
           materialBackdropContainer(effect.layer) && materialBackdropContainer(effect.layer).filters.count > 0 ? 1 : 0,
           effect.bounds.size.width,effect.bounds.size.height);
  return 1;
 }
}

int32_t kira_mac_glass_surface(double x,double y,double width,double height,double radius,
                               double bend,double blur,double r,double g,double b,double opacity) {
 @autoreleasepool {
  KGState *s=active;
  if(!s||!kiraOnMainThread()||!isfinite(x)||!isfinite(y)||width<2||height<2||s->used>=512)return 0;
  KGCell *c=cellAt(s,s->used);
  radius=fmax(0,fmin(radius,fmin(width,height)*0.5));
  if(!updateMap(s,c,width,height,radius,bend,0.0,0.0))return 0;
  kiraTransactionBegin();
  c->surface.hidden=NO;c->surface.frame=CGRectMake(x,s->height-y-height,width,height);
  c->surface.cornerRadius=radius;c->surface.cornerCurve=kCACornerCurveContinuous;
  c->surface.opacity=fmax(0,fmin(1,opacity));
  c->backdrop.frame=c->surface.bounds;c->backdrop.cornerRadius=radius;c->backdrop.masksToBounds=YES;
  c->tint.frame=c->surface.bounds;
  CGColorRef tint=CGColorCreateGenericRGB(fmax(0,fmin(r,1)),fmax(0,fmin(g,1)),fmax(0,fmin(b,1)),0.10);
  c->tint.backgroundColor=tint;
  CGColorRelease(tint);
  c->rim.frame=c->surface.bounds;c->rim.cornerRadius=radius;c->rim.cornerCurve=kCACornerCurveContinuous;
  c->rim.borderWidth=1.0;
  CGColorRef rimColor=CGColorCreateGenericRGB(1,1,1,0.42);
  c->rim.borderColor=rimColor;
  CGColorRelease(rimColor);
  id gauss=makeFilter(@"gaussianBlur");
  [gauss setValue:kiraNumber(fmax(0,fmin(blur,32))) forKey:@"inputRadius"];
  c->backdrop.filters=gauss?kiraArray(gauss):nil;
  id disp=makeFilter(@"displacementMap");
  [disp setValue:(id)c->image forKey:@"inputMaskImage"];
  [disp setValue:kiraNumber(-fmax(0,fmin(bend*65,115))) forKey:@"inputAmount"];
  [disp setValue:kiraPointValue(NSMakePoint(0.5,0.5)) forKey:@"inputOffset"];
  c->surface.filters=disp?kiraArray(disp):nil;
  static unsigned int glassDiagnostics = 0;
  if (getenv("KIRA_MAC_GLASS_DEBUG") && glassDiagnostics++ < 24) {
   fprintf(stderr, "NATIVE_GLASS_DRAW: index=%lu x=%.1f y=%.1f w=%.1f h=%.1f radius=%.1f bend=%.2f blur=%.2f opacity=%.2f\n",
      (unsigned long)s->used,x,y,width,height,radius,bend,blur,opacity);
  }
  kiraTransactionCommit();s->used++;return 1;
 }
}
void kira_mac_glass_end(void) {
 @autoreleasepool {
  KGState *s=active;if(!s)return;
  kiraTransactionBegin();
  for(NSUInteger i=s->used;i<s->cells.count;i++)((KGCell *)[s->cells objectAtIndex:i])->surface.hidden=YES;
  kiraTransactionCommit();active=nil;
 }
}
