import SwiftUI
import Metal
import UIKit

struct ComicArchiveTarget: Identifiable {
    let id: String
    let title: String
}

enum ReaderPageSource: Identifiable, Hashable {
    case url(URL)
    case comicArchivePage(assetId: String, pageIndex: Int, fallbackURL: URL)
    case remoteAsset(assetId: String, remotePath: String, fallbackURL: URL)

    var id: String {
        switch self {
        case .url(let u):
            return "url:\(u.absoluteString)"
        case .comicArchivePage(let aid, let idx, _):
            return "arc:\(aid)#\(idx)"
        case .remoteAsset(let aid, let path, _):
            return "rem:\(aid)|\(path)"
        }
    }

    var cacheKey: String { id }
}

// MARK: - CoreML ANE + Multi-Pass Metal 3 Image Enhancer & Smart Auto-Crop

enum ReaderEnhanceMode: String, CaseIterable, Identifiable {
    case off = "off"
    case anime = "anime"
    case manga = "manga"
    case photo = "photo"
    var id: String { rawValue }
    var label: String {
        switch self {
        case .off: return "关闭"
        case .anime: return "漫画超清"
        case .manga: return "老漫清洗"
        case .photo: return "写真质感"
        }
    }
    var shortLabel: String {
        switch self {
        case .off: return "原图"
        case .anime: return "漫画超清"
        case .manga: return "老漫清洗"
        case .photo: return "写真质感"
        }
    }
}

enum ReaderEnhanceEngine: String, CaseIterable, Identifiable {
    case ai = "ai"
    case gpu = "gpu"
    var id: String { rawValue }
    var label: String {
        switch self {
        case .ai: return "AI 超清 (ANE)"
        case .gpu: return "极速 GPU"
        }
    }
}

enum ReaderEnhanceStrength: String, CaseIterable, Identifiable {
    case light = "light"
    case standard = "standard"
    case strong = "strong"
    var id: String { rawValue }
    var label: String {
        switch self {
        case .light: return "轻"
        case .standard: return "标准"
        case .strong: return "强"
        }
    }
    var factor: Float {
        switch self {
        case .light: return 0.65
        case .standard: return 1.0
        case .strong: return 1.45
        }
    }
}

enum ReaderLayoutMode: String, CaseIterable, Identifiable {
    case strip = "strip"
    case single = "single"
    case manga = "manga"
    case double = "double"
    var id: String { rawValue }
    var label: String {
        switch self {
        case .strip: return "条漫"
        case .single: return "单页"
        case .manga: return "日漫 (右→左)"
        case .double: return "双页"
        }
    }
    var shortLabel: String {
        switch self {
        case .strip: return "条漫"
        case .single: return "单页"
        case .manga: return "日漫"
        case .double: return "双页"
        }
    }
}

enum ReaderKind: String {
    case comic
    case gallery
}

final class MetalImageEnhancer {
    static let shared = MetalImageEnhancer()

    private let device: MTLDevice?
    private let queue: MTLCommandQueue?
    private let a4kConv0: MTLComputePipelineState?
    private let a4kConv1: MTLComputePipelineState?
    private let a4kConv2: MTLComputePipelineState?
    private let a4kConv3: MTLComputePipelineState?
    private let mangaPass1: MTLComputePipelineState?
    private let mangaPass2: MTLComputePipelineState?
    private let photoPass1: MTLComputePipelineState?
    private let photoPass2: MTLComputePipelineState?
    private let cache = NSCache<NSString, UIImage>()
    private let workQueue = DispatchQueue(label: "pml.metal.enhancer.serial", qos: .utility)
    private let stateLock = NSLock()
    private var modelObserver: NSObjectProtocol?

    private final class QueuedJob {
        let key: String
        let image: UIImage
        let mode: ReaderEnhanceMode
        let engine: ReaderEnhanceEngine
        let strength: ReaderEnhanceStrength
        let autoCrop: Bool
        var highPriority: Bool
        var continuations: [(id: UUID, cont: CheckedContinuation<UIImage?, Never>)] = []

        init(
            key: String,
            image: UIImage,
            mode: ReaderEnhanceMode,
            engine: ReaderEnhanceEngine,
            strength: ReaderEnhanceStrength,
            autoCrop: Bool,
            highPriority: Bool
        ) {
            self.key = key
            self.image = image
            self.mode = mode
            self.engine = engine
            self.strength = strength
            self.autoCrop = autoCrop
            self.highPriority = highPriority
        }
    }

    private var pendingJobs: [QueuedJob] = []
    private var activeJobsByKey: [String: QueuedJob] = [:]
    private var isDraining = false

    private static let shaderSource = """
    #include <metal_stdlib>
    using namespace metal;

    inline float luma(float3 col) {
        return dot(col, float3(0.299, 0.587, 0.114));
    }

    inline float3 rgb2ycbcr(float3 c) {
        float y  = dot(c, float3(0.299, 0.587, 0.114));
        float cb = (c.b - y) * 0.564 + 0.5;
        float cr = (c.r - y) * 0.713 + 0.5;
        return float3(y, cb, cr);
    }

    inline float3 ycbcr2rgb(float3 ycc) {
        float y  = ycc.x;
        float cb = ycc.y - 0.5;
        float cr = ycc.z - 0.5;
        float r = y + 1.403 * cr;
        float g = y - 0.344 * cb - 0.714 * cr;
        float b = y + 1.773 * cb;
        return clamp(float3(r, g, b), 0.0, 1.0);
    }

    inline float skin_likelihood(float3 col) {
        float maxC = max(col.r, max(col.g, col.b));
        float minC = min(col.r, min(col.g, col.b));
        float rgDiff = col.r - col.g;
        float warm = smoothstep(0.02, 0.14, rgDiff) * smoothstep(0.01, 0.12, col.g - col.b);
        float satOk = smoothstep(0.04, 0.22, maxC - minC) * smoothstep(0.75, 0.35, maxC - minC);
        float lumOk = smoothstep(0.18, 0.42, col.r) * smoothstep(0.98, 0.72, col.r);
        return clamp(warm * satOk * lumOk, 0.0, 1.0);
    }

    // -------------------------------------------------------------------------
    // Anime4K v4.0 Restore-CNN-(S) (4-Pass Real Convolutional Neural Network)
    // -------------------------------------------------------------------------

    kernel void a4k_conv0(
        texture2d<float, access::sample> inTex [[texture(0)]],
        texture2d<float, access::write> outTex [[texture(1)]],
        uint2 gid [[thread_position_in_grid]]
    ) {
        uint w = outTex.get_width();
        uint h = outTex.get_height();
        if (gid.x >= w || gid.y >= h) return;
        constexpr sampler s(coord::normalized, address::clamp_to_edge, filter::linear);
        float2 uv = (float2(gid) + 0.5) / float2(w, h);
        float2 texel = 1.0 / float2(inTex.get_width(), inTex.get_height());
        #define A4K_SAMPLE(dx, dy) inTex.sample(s, uv + float2(dx, dy) * texel)
        float4 result = float4x4(-0.19288683, -0.21397883, 0.111997396, -0.04791413, -0.26682988, -0.06144587, -0.03601853, -0.16693151, 0.038494494, -0.16651472, 0.147657, -0.083003886, 0.0, 0.0, 0.0, 0.0) * A4K_SAMPLE(-1.0, -1.0);
        result += float4x4(-0.14286195, 0.08746566, -0.40107322, 0.12390977, -0.33392772, -0.18703035, -0.21326795, 0.04780781, -0.15155545, -0.0010025925, -0.1554875, -0.10676251, 0.0, 0.0, 0.0, 0.0) * A4K_SAMPLE(-1.0, 0.0);
        result += float4x4(0.28095165, 0.022872915, -0.21342312, -0.29982176, 0.025937587, -0.055012174, -0.33779636, 0.0015666655, 0.076416336, 0.06656033, -0.1557806, 0.1078894, 0.0, 0.0, 0.0, 0.0) * A4K_SAMPLE(-1.0, 1.0);
        result += float4x4(-0.31584853, 0.07527119, 0.30713862, -0.34014285, -0.50103146, -0.07217874, 0.512807, -0.09597398, -0.32097813, -0.051580857, -0.022466356, 0.01148551, 0.0, 0.0, 0.0, 0.0) * A4K_SAMPLE(0.0, -1.0);
        result += float4x4(-0.026032459, -0.04193211, 0.37703893, -0.031916667, -0.27421117, 1.0906446, -0.049654085, -0.19814016, 0.07819544, 0.06003738, 0.1405805, -0.0064135445, 0.0, 0.0, 0.0, 0.0) * A4K_SAMPLE(0.0, 0.0);
        result += float4x4(0.041450135, 0.11319654, -0.23237701, 0.08443178, 0.53344345, 0.30857387, -0.057264958, -0.1575803, 0.2325609, -0.027797326, -0.04544767, -0.18720597, 0.0, 0.0, 0.0, 0.0) * A4K_SAMPLE(0.0, 1.0);
        result += float4x4(0.2531829, -0.074966915, -0.27800754, -0.3146097, 0.20126024, -0.5380133, -0.15082566, -0.19021043, 0.29951036, 0.17123336, -0.01681872, -0.12574998, 0.0, 0.0, 0.0, 0.0) * A4K_SAMPLE(1.0, -1.0);
        result += float4x4(0.25203633, 0.19882993, 0.14906439, 0.13593598, 0.40712556, 0.084902965, 0.42969635, 0.2961132, -0.057267334, -0.030388135, 8.8084314e-05, 0.0210724, 0.0, 0.0, 0.0, 0.0) * A4K_SAMPLE(1.0, 0.0);
        result += float4x4(-0.13459359, -0.12199573, 0.12591946, 0.24736497, 0.2033463, -0.09388599, -0.094370656, 0.1071285, -0.18479438, -0.066625565, 0.08279283, 0.20130983, 0.0, 0.0, 0.0, 0.0) * A4K_SAMPLE(1.0, 1.0);
        result += float4(-0.011108127, -0.07481861, 0.07640154, 0.4964964);
        outTex.write(result, gid);
        #undef A4K_SAMPLE
    }

    kernel void a4k_conv1(
        texture2d<float, access::sample> inTex [[texture(0)]],
        texture2d<float, access::write> outTex [[texture(1)]],
        uint2 gid [[thread_position_in_grid]]
    ) {
        uint w = outTex.get_width();
        uint h = outTex.get_height();
        if (gid.x >= w || gid.y >= h) return;
        constexpr sampler s(coord::normalized, address::clamp_to_edge, filter::linear);
        float2 uv = (float2(gid) + 0.5) / float2(w, h);
        float2 texel = 1.0 / float2(inTex.get_width(), inTex.get_height());
        #define A4K_POS(dx, dy) max(inTex.sample(s, uv + float2(dx, dy) * texel), 0.0)
        #define A4K_NEG(dx, dy) max(-inTex.sample(s, uv + float2(dx, dy) * texel), 0.0)
        float4 result = float4x4(-0.056432575, 0.0028165397, -0.026325442, -0.14802271, 0.16885762, -0.062179096, -0.2332292, 0.17513658, -0.08011296, 0.02947316, 0.014771492, -0.17946689, 0.026012989, -0.09823925, 0.036625937, -0.06924322) * A4K_POS(-1.0, -1.0);
        result += float4x4(-0.13571467, 0.09831142, 0.12911566, 0.06305893, -0.07188695, -0.20161287, 0.3858435, -0.21069056, -0.12294444, -0.1404628, -0.022659872, 0.23008968, 0.10969853, 0.17640765, 0.39796907, 0.20413099) * A4K_POS(-1.0, 0.0);
        result += float4x4(-0.0061665224, 0.055102807, -0.0059629944, -0.021429887, 0.061626043, 0.16898955, -0.21215646, 0.16510476, 0.2238265, 0.19429931, 0.09874656, 0.06828208, -0.122404456, -0.00026717107, -0.28203064, -0.29979932) * A4K_POS(-1.0, 1.0);
        result += float4x4(-0.22735378, 0.14538136, 0.11549746, 0.194148, -0.09841722, -0.0661309, 0.348576, -0.017375294, -0.044078812, 0.1298332, 0.04793373, -0.30687734, 0.08353025, 0.083519086, 0.10766399, 0.31796935) * A4K_POS(0.0, -1.0);
        result += float4x4(0.048365135, -0.17566709, -0.33212858, -0.052667376, -0.26443407, -0.010216014, 0.1573303, 0.05725314, 0.08140953, -0.09664591, 0.076109104, -0.026773714, 0.07732627, 0.10188082, -0.28266954, -0.16230233) * A4K_POS(0.0, 0.0);
        result += float4x4(0.29931107, 0.117944, -0.10414009, 0.12795551, 0.12576093, 0.17082554, -0.15803693, 0.13430743, -0.025801308, -0.10797019, 0.0721032, 0.2825884, -0.11025257, 0.12798019, 0.081827976, -0.050441865) * A4K_POS(0.0, 1.0);
        result += float4x4(-0.11827391, 0.08306765, -0.3430314, 0.07898041, -0.023839617, -0.019507334, 0.23176382, -0.40992323, 0.09411734, 0.38415068, -0.25845516, -0.29984522, 0.1470966, -0.0684779, -0.07071314, -0.026773235) * A4K_POS(1.0, -1.0);
        result += float4x4(0.19091596, 0.082110435, -0.5266589, -0.1744098, -0.015838385, -0.046316292, 0.023171103, -0.03731331, 0.2642396, 0.31824252, -0.041754793, -0.09525519, -0.14696182, 0.052168854, 0.039857205, -0.027555354) * A4K_POS(1.0, 0.0);
        result += float4x4(0.15207373, 0.09845733, 0.0142631065, 0.096375965, 0.06089903, 0.17902578, -0.42391995, 0.22475442, 0.016356342, -0.06277531, -0.12173141, -0.18635495, -0.0013459618, 0.15725887, 0.019310836, 0.20293565) * A4K_POS(1.0, 1.0);
        result += float4x4(-0.18395247, 0.30672902, 0.09034339, 0.1821889, -0.0419004, -0.2169228, -0.14052129, 0.11006559, 0.1709272, 0.51062274, 0.13758625, -0.2242552, -0.030382963, 0.3357568, -0.26491287, 0.02501938) * A4K_NEG(-1.0, -1.0);
        result += float4x4(0.040511727, 0.12523083, -0.27318433, 0.08388512, 0.25354835, 0.3404216, -0.2632471, -0.17784123, 0.2732347, 0.4468553, 0.084667034, -0.1856242, 0.034099877, -0.00954992, -0.32751867, -0.062207516) * A4K_NEG(-1.0, 0.0);
        result += float4x4(0.17564747, 0.11645554, -0.16362113, 0.105654195, -0.2762563, -0.1413764, 0.23264363, -0.14000498, 0.095402054, 0.0715738, -0.19346157, -0.028285999, 0.009799127, 0.04059529, 0.19688335, 0.1282381) * A4K_NEG(-1.0, 1.0);
        result += float4x4(0.23575781, -0.11446148, -0.20504695, 0.035568226, 0.36890212, -0.85968876, -0.18545328, 0.33796397, -0.30916876, -0.10445518, -0.3046253, 0.33271998, -0.06263589, -0.2160114, -0.16383372, -0.31173357) * A4K_NEG(0.0, -1.0);
        result += float4x4(0.20469664, 0.4039374, -0.070057206, 0.030353077, 0.39843914, -0.15490077, -0.24476516, 0.38238233, -0.21809858, 0.23496576, -0.051794037, 0.033664484, -0.14411364, -0.2515329, 0.124655396, -0.05818785) * A4K_NEG(0.0, 0.0);
        result += float4x4(-0.09065731, -0.16787091, 0.013269188, 0.23687351, -0.41504318, -0.048163068, 0.31760025, -0.33648986, 0.29752317, 0.2926866, 0.14408836, -0.33382463, -0.15873958, -0.121961035, 0.11797893, 0.09000567) * A4K_NEG(0.0, 1.0);
        result += float4x4(0.13356976, 0.013763947, 0.012169505, -0.109594524, 0.03417223, 0.7031121, 0.65146804, 0.5250268, -0.50132495, -0.419648, 0.2940041, 0.83051753, -0.17595838, 0.1633008, -0.018587278, 0.079596795) * A4K_NEG(1.0, -1.0);
        result += float4x4(0.07570128, -0.1581438, 0.03904949, 0.14890033, -0.054611947, 0.17469402, -0.44252598, 0.036181703, -0.4981031, -0.37507218, -0.18466389, 0.2645845, 0.25189674, -0.025896115, 0.034307647, -0.020462232) * A4K_NEG(1.0, 0.0);
        result += float4x4(-0.11645865, 0.02296537, 0.040909223, 0.015069485, 0.062284566, -0.22526766, 0.09241534, -0.32623053, 0.18208642, 0.3954284, 0.2884468, -0.25137675, -0.037232924, -0.10185309, -0.17956531, 0.018966453) * A4K_NEG(1.0, 1.0);
        result += float4(-0.16371979, -0.024620198, -0.035754893, 0.04176776);
        outTex.write(result, gid);
        #undef A4K_POS
        #undef A4K_NEG
    }

    kernel void a4k_conv2(
        texture2d<float, access::sample> inTex [[texture(0)]],
        texture2d<float, access::write> outTex [[texture(1)]],
        uint2 gid [[thread_position_in_grid]]
    ) {
        uint w = outTex.get_width();
        uint h = outTex.get_height();
        if (gid.x >= w || gid.y >= h) return;
        constexpr sampler s(coord::normalized, address::clamp_to_edge, filter::linear);
        float2 uv = (float2(gid) + 0.5) / float2(w, h);
        float2 texel = 1.0 / float2(inTex.get_width(), inTex.get_height());
        #define A4K_POS(dx, dy) max(inTex.sample(s, uv + float2(dx, dy) * texel), 0.0)
        #define A4K_NEG(dx, dy) max(-inTex.sample(s, uv + float2(dx, dy) * texel), 0.0)
        float4 result = float4x4(0.01921286, -0.26684764, -0.12663573, 0.31641877, -0.25313398, 0.12264074, 0.58750325, -0.14084283, 0.5837018, -0.042300556, -0.20435576, -0.009954825, 0.060783498, 0.05540401, 0.2205112, -0.06578902) * A4K_POS(-1.0, -1.0);
        result += float4x4(-0.21930243, -0.03774968, 0.22615197, 0.18338196, 0.011201461, -0.271034, 0.00573116, -0.12248194, 0.47990513, 0.2982416, -0.1087603, -0.050099242, -0.07620939, -0.07148229, 0.03691984, -0.16796488) * A4K_POS(-1.0, 0.0);
        result += float4x4(-0.14962853, -0.053769328, 0.02387081, 0.22002189, 0.052237745, -0.26160842, -0.08603077, 0.012542448, 0.08119985, 0.075785555, -0.33437458, -0.43373227, -0.13206963, -0.08759176, -0.03288923, -0.09799959) * A4K_POS(-1.0, 1.0);
        result += float4x4(-0.1305593, -0.5974288, 0.06058367, 0.08406488, 0.013692483, 0.06646377, 0.16469325, 0.08990975, 0.42217395, -0.11289523, -0.06165009, 0.48556912, -0.15702641, -0.19922857, -0.0035429662, -0.0022089656) * A4K_POS(0.0, -1.0);
        result += float4x4(-0.1964807, 0.038099788, 0.21587034, 0.039734077, -0.07063389, 0.11604167, -0.24558097, -0.08900199, -0.7684516, -0.1037487, -0.09380674, 0.33144563, -0.16653742, 0.0028585843, -0.33774406, -0.0528696) * A4K_POS(0.0, 0.0);
        result += float4x4(-0.27298656, -0.05665099, 0.09661685, 0.19780266, 0.1025106, -0.22055034, -0.21218458, -0.040628925, 0.0095010325, 0.13118382, -0.42582452, -0.22197723, 0.21006055, -0.06189587, -0.15285942, -0.09526762) * A4K_POS(0.0, 1.0);
        result += float4x4(-0.14494462, -0.046788953, 0.065877035, 0.09911713, 0.35096622, 0.16682479, 0.028363144, 0.36037162, 0.29413632, 0.28212717, -0.025364442, -0.3406269, 0.047262143, -0.11892685, -0.008032766, 0.29743317) * A4K_POS(1.0, -1.0);
        result += float4x4(-0.15191558, -0.36980554, 0.14555687, 0.0043930537, -0.012661432, 0.15737776, -0.115250416, 0.10324491, 0.24491951, -0.15575431, -0.27802598, 0.21959937, 0.18063772, 0.4455559, -0.09693302, 0.33382267) * A4K_POS(1.0, 0.0);
        result += float4x4(0.2717801, 0.13452889, 0.14105384, 0.16324317, -0.40111846, 0.1154301, -0.0076733204, -0.09697362, 0.44306824, -0.02831414, -0.2153124, -0.12075326, 0.060776163, 0.30347148, -0.0036976219, -0.12070682) * A4K_POS(1.0, 1.0);
        result += float4x4(-0.39780128, -0.29875937, -0.12952097, 0.080333896, 0.07520163, 0.021689568, -0.23121156, -0.038140096, -0.1593877, 0.017156163, -0.06038025, 0.009244022, -0.13917233, 0.30957314, 0.243109, -0.104947075) * A4K_NEG(-1.0, -1.0);
        result += float4x4(-0.07965157, 0.06776501, -0.13288979, 0.005851189, -0.08768168, -0.03689969, 0.12034646, 0.22441491, 0.14453568, -0.17648841, -0.3378289, -0.018329712, 0.11722939, -0.34161824, 0.08424494, -0.01400687) * A4K_NEG(-1.0, 0.0);
        result += float4x4(0.08153887, 0.07222914, -0.14663404, -0.038526025, -0.07385973, 0.18440577, 0.35890242, 0.17084727, 0.26345527, 0.15280858, -0.007446105, -0.024403179, -0.30336383, -0.22978698, 0.11612946, -0.23614909) * A4K_NEG(-1.0, 1.0);
        result += float4x4(-0.07447396, 0.09023449, -0.13798, -0.086943336, -0.30787337, 0.15087669, 0.14418626, -0.03371195, 0.048989657, -0.13075387, -0.13458036, -0.059836224, 0.06495196, 0.269715, 0.3674355, 0.38956037) * A4K_NEG(0.0, -1.0);
        result += float4x4(0.34981915, -0.048779126, 0.31717536, 0.38080826, -0.20149232, -0.82969636, -0.10167862, 0.6382858, 0.25976858, 0.4370118, -0.04724865, -0.10014156, 0.19380626, -0.080370255, 0.09578106, -0.035166856) * A4K_NEG(0.0, 0.0);
        result += float4x4(-0.026443917, 0.4132611, 0.01822534, 0.12742202, -0.26652107, -0.2996705, 0.30905882, 0.07989903, 0.38249823, 0.21486135, 0.025314959, -0.14717339, -0.13344015, -0.32088286, -0.2833883, -0.30973712) * A4K_NEG(0.0, 1.0);
        result += float4x4(0.021517841, 0.006556378, 0.2025686, -0.12044382, -0.38583103, -0.0027515136, -0.06556736, -0.097090125, 0.04676486, -0.11954886, -0.051612873, 0.07831412, -0.18823163, -0.16542958, 0.04245155, 0.6437998) * A4K_NEG(1.0, -1.0);
        result += float4x4(-0.39475346, -0.2936861, 0.26768062, -0.28151843, 0.21935691, 0.2101108, -0.15455097, 0.19548604, 0.09188909, -0.020147726, 0.103328265, -0.12574542, -0.34167948, 0.07523185, -0.17669058, 0.62446547) * A4K_NEG(1.0, 0.0);
        result += float4x4(-0.37661025, -0.29630858, 0.05451026, 0.1611643, 0.14079669, -0.2170294, -0.038716137, 0.13514164, -0.21235192, -0.07860726, -0.005749412, 0.025625167, -0.13297133, 0.33012658, -0.27434957, -0.18416783) * A4K_NEG(1.0, 1.0);
        result += float4(-0.0036821906, -0.050239526, -0.01355402, 0.00048220603);
        outTex.write(result, gid);
        #undef A4K_POS
        #undef A4K_NEG
    }

    kernel void a4k_conv3_out(
        texture2d<float, access::sample> origTex [[texture(0)]],
        texture2d<float, access::sample> featTex [[texture(1)]],
        texture2d<float, access::write> outTex [[texture(2)]],
        constant float &mixAmt [[buffer(0)]],
        uint2 gid [[thread_position_in_grid]]
    ) {
        uint w = outTex.get_width();
        uint h = outTex.get_height();
        if (gid.x >= w || gid.y >= h) return;
        constexpr sampler s(coord::normalized, address::clamp_to_edge, filter::linear);
        float2 uv = (float2(gid) + 0.5) / float2(w, h);
        float2 texel = 1.0 / float2(featTex.get_width(), featTex.get_height());
        #define A4K_POS(dx, dy) max(featTex.sample(s, uv + float2(dx, dy) * texel), 0.0)
        #define A4K_NEG(dx, dy) max(-featTex.sample(s, uv + float2(dx, dy) * texel), 0.0)
        float4 result = float4x4(0.15873, 0.17989138, 0.14648493, 0.0, -0.017379675, -0.017363746, -0.019855022, 0.0, 0.009670625, 0.0070157526, 0.0075994316, 0.0, 0.025388412, 0.027231036, 0.024052646, 0.0) * A4K_POS(-1.0, -1.0);
        result += float4x4(0.048195973, 0.041760173, 0.037366055, 0.0, -0.115950756, -0.12887983, -0.12535639, 0.0, 0.032125086, 0.03397254, 0.032950625, 0.0, 0.01223746, 0.020822672, 0.0161561, 0.0) * A4K_POS(-1.0, 0.0);
        result += float4x4(0.0890567, 0.094453335, 0.09014035, 0.0, 0.016081346, 0.017434116, 0.020783134, 0.0, -0.011775135, -0.010094134, -0.018522855, 0.0, 0.072103254, 0.07940666, 0.065876864, 0.0) * A4K_POS(-1.0, 1.0);
        result += float4x4(-0.04841196, -0.06963968, -0.056574684, 0.0, 0.10912542, 0.11813441, 0.10643838, 0.0, -0.013013885, -0.01562045, -0.013802797, 0.0, 0.037505716, 0.04352026, 0.04645123, 0.0) * A4K_POS(0.0, -1.0);
        result += float4x4(-0.3472869, -0.36243078, -0.33530185, 0.0, 0.23654196, 0.2305048, 0.22150646, 0.0, -0.045226905, -0.041799217, -0.042511635, 0.0, -0.10267792, -0.1123385, -0.10845448, 0.0) * A4K_POS(0.0, 0.0);
        result += float4x4(0.011987401, 0.012285043, 0.007813165, 0.0, -0.15911353, -0.17523928, -0.1535267, 0.0, 0.15675929, 0.16531634, 0.15948962, 0.0, -0.09240023, -0.09513292, -0.084187366, 0.0) * A4K_POS(0.0, 1.0);
        result += float4x4(0.069052905, 0.07278333, 0.0756627, 0.0, -0.012180326, -0.018794727, -0.031050753, 0.0, -0.044663202, -0.04362803, -0.038904265, 0.0, -0.008540197, -0.011201734, -0.01556625, 0.0) * A4K_POS(1.0, -1.0);
        result += float4x4(-0.08261173, -0.09042543, -0.07589266, 0.0, 0.043515377, 0.045066774, 0.04037769, 0.0, -0.06262993, -0.07469342, -0.058593787, 0.0, 0.026696987, 0.028740842, 0.037405368, 0.0) * A4K_POS(1.0, 0.0);
        result += float4x4(0.07975598, 0.09597654, 0.08997132, 0.0, -0.07844719, -0.07880916, -0.06835411, 0.0, 0.05668995, 0.050163813, 0.053357534, 0.0, -0.020040333, -0.019867316, -0.01907621, 0.0) * A4K_POS(1.0, 1.0);
        result += float4x4(-0.017078733, -0.017393313, -0.008266595, 0.0, -0.0033478448, -0.0027439648, -0.0042334674, 0.0, -0.06354017, -0.062058125, -0.04652064, 0.0, -0.010787706, -0.0062706997, -0.007573461, 0.0) * A4K_NEG(-1.0, -1.0);
        result += float4x4(-0.019895451, -0.016341688, -0.008712399, 0.0, 0.026231976, 0.023955572, 0.0216376, 0.0, -0.061950512, -0.05481285, -0.05261985, 0.0, -0.018804235, -0.016235247, -0.0131616965, 0.0) * A4K_NEG(-1.0, 0.0);
        result += float4x4(-0.055628926, -0.063315354, -0.057192408, 0.0, -0.0256364, -0.028660972, -0.02937357, 0.0, -0.017604912, -0.020851422, -0.016070362, 0.0, -0.0870202, -0.0832279, -0.07525406, 0.0) * A4K_NEG(-1.0, 1.0);
        result += float4x4(0.062738225, 0.07106593, 0.061644047, 0.0, -0.06068257, -0.06983662, -0.066070385, 0.0, 0.024919355, 0.03227179, 0.028569462, 0.0, -0.07866227, -0.098967604, -0.092128105, 0.0) * A4K_NEG(0.0, -1.0);
        result += float4x4(0.040397774, 0.047241107, 0.03962998, 0.0, -0.09112752, -0.10057507, -0.09301817, 0.0, 0.10833967, 0.101835825, 0.10027467, 0.0, 0.27189335, 0.27433604, 0.26781923, 0.0) * A4K_NEG(0.0, 0.0);
        result += float4x4(-0.044211388, -0.042373534, -0.03658007, 0.0, 0.113148406, 0.12423258, 0.107804194, 0.0, -0.17081551, -0.18562958, -0.17475435, 0.0, 0.09636739, 0.10763415, 0.093332425, 0.0) * A4K_NEG(0.0, 1.0);
        result += float4x4(-0.03798545, -0.047811143, -0.050768293, 0.0, 0.018775463, 0.026812987, 0.03452908, 0.0, 0.0055677597, 0.0039081173, -0.0017878668, 0.0, -0.10728597, -0.12618187, -0.109045394, 0.0) * A4K_NEG(1.0, -1.0);
        result += float4x4(0.06359783, 0.064184755, 0.04934199, 0.0, -0.009819327, -0.006616115, -0.007431496, 0.0, 0.025055679, 0.024787048, 0.017360551, 0.0, -0.047140837, -0.061695747, -0.06440822, 0.0) * A4K_NEG(1.0, 0.0);
        result += float4x4(0.060199022, 0.06482763, 0.059514645, 0.0, 0.026998974, 0.028776823, 0.024897143, 0.0, 0.17968474, 0.19337215, 0.16760105, 0.0, 0.0075838566, 0.010503482, 0.011993149, 0.0) * A4K_NEG(1.0, 1.0);
        result += float4(-0.0052927984, -0.0060193934, -0.0048643993, 0.0);
        float3 orig = origTex.sample(s, uv).rgb;
        float3 restored = clamp(orig + result.rgb, 0.0, 1.0);
        float3 finalCol = mix(orig, restored, clamp(mixAmt, 0.0, 1.35));
        outTex.write(float4(clamp(finalCol, 0.0, 1.0), 1.0), gid);
        #undef A4K_POS
        #undef A4K_NEG
    }

    // -------------------------------------------------------------------------
    // Old Manga Cleanse (2-Pass): Bilateral de-JPEG + Paper Bleach + Screentone Guard
    // -------------------------------------------------------------------------

    kernel void manga_cleanse_p1(
        texture2d<float, access::sample> inTex [[texture(0)]],
        texture2d<float, access::write> outTex [[texture(1)]],
        uint2 gid [[thread_position_in_grid]]
    ) {
        uint w = outTex.get_width();
        uint h = outTex.get_height();
        if (gid.x >= w || gid.y >= h) return;
        constexpr sampler s(coord::normalized, address::clamp_to_edge, filter::linear);
        float2 uv = (float2(gid) + 0.5) / float2(w, h);
        float2 texel = 1.0 / float2(inTex.get_width(), inTex.get_height());

        float3 center = inTex.sample(s, uv).rgb;
        float cLum = luma(center);

        // Edge-preserving 3x3 bilateral denoise
        float3 sumCol = center * 1.4;
        float sumW = 1.4;
        for (int dy = -1; dy <= 1; dy++) {
            for (int dx = -1; dx <= 1; dx++) {
                if (dx == 0 && dy == 0) continue;
                float3 nb = inTex.sample(s, uv + float2(float(dx), float(dy)) * texel).rgb;
                float diff = luma(nb) - cLum;
                float wRange = exp(-(diff * diff) / (2.0 * 0.055 * 0.055));
                float wSpat = (dx == 0 || dy == 0) ? 0.85 : 0.6;
                float weight = wRange * wSpat;
                sumCol += nb * weight;
                sumW += weight;
            }
        }
        float3 denoised = sumCol / sumW;

        // Sparse 9-tap local paper background estimation (bias toward bright paper taps)
        float paperSum = 0.0;
        float paperW = 0.001;
        for (int oy = -2; oy <= 2; oy++) {
            for (int ox = -2; ox <= 2; ox++) {
                float3 p = inTex.sample(s, uv + float2(float(ox * 4), float(oy * 4)) * texel).rgb;
                float pl = luma(p);
                float bw = smoothstep(0.45, 0.82, pl);
                paperSum += pl * bw;
                paperW += bw;
            }
        }
        float localBg = clamp(paperSum / paperW, 0.72, 0.99);
        outTex.write(float4(denoised, localBg), gid);
    }

    kernel void manga_cleanse_p2(
        texture2d<float, access::sample> inTex [[texture(0)]],
        texture2d<float, access::sample> featTex [[texture(1)]],
        texture2d<float, access::write> outTex [[texture(2)]],
        constant float &strength [[buffer(0)]],
        uint2 gid [[thread_position_in_grid]]
    ) {
        uint w = outTex.get_width();
        uint h = outTex.get_height();
        if (gid.x >= w || gid.y >= h) return;
        constexpr sampler s(coord::normalized, address::clamp_to_edge, filter::linear);
        float2 uv = (float2(gid) + 0.5) / float2(w, h);
        float2 texel = 1.0 / float2(featTex.get_width(), featTex.get_height());

        float4 cFeat = featTex.sample(s, uv);
        float3 den = cFeat.rgb;
        float localBg = cFeat.a;
        float lc = luma(den);

        float l00 = luma(featTex.sample(s, uv + float2(-texel.x, -texel.y)).rgb);
        float l10 = luma(featTex.sample(s, uv + float2(0.0, -texel.y)).rgb);
        float l20 = luma(featTex.sample(s, uv + float2(texel.x, -texel.y)).rgb);
        float l01 = luma(featTex.sample(s, uv + float2(-texel.x, 0.0)).rgb);
        float l21 = luma(featTex.sample(s, uv + float2(texel.x, 0.0)).rgb);
        float l02 = luma(featTex.sample(s, uv + float2(-texel.x, texel.y)).rgb);
        float l12 = luma(featTex.sample(s, uv + float2(0.0, texel.y)).rgb);
        float l22 = luma(featTex.sample(s, uv + float2(texel.x, texel.y)).rgb);

        // Screentone guard: detect oscillating dot patterns so screentones never fry into speckles
        float orthAvg = (l10 + l01 + l21 + l12) * 0.25;
        float diagAvg = (l00 + l20 + l02 + l22) * 0.25;
        float osc = abs(lc - orthAvg) + abs(orthAvg - diagAvg);
        float midtone = smoothstep(0.18, 0.35, lc) * smoothstep(0.86, 0.65, lc);
        float screentone = smoothstep(0.08, 0.24, osc) * midtone;

        // Adaptive local scan paper normalization (whiten dingy/yellowed scan backgrounds, deepen ink)
        float chroma = max(den.r, max(den.g, den.b)) - min(den.r, min(den.g, den.b));
        float monoMask = smoothstep(0.16, 0.04, chroma);
        float whitePt = mix(1.0, max(0.82, localBg), 0.72 * clamp(strength, 0.4, 1.2) * monoMask);
        float blackPt = mix(0.0, 0.075 * clamp(strength, 0.5, 1.3), monoMask);
        float3 leveled = clamp((den - blackPt) / max(0.55, whitePt - blackPt), 0.0, 1.0);

        // Screentone-safe luminance clarity
        float avgNb = (l00 + l10 + l20 + l01 + l21 + l02 + l12 + l22) / 8.0;
        float detail = lc - avgNb;
        float sharpGain = 0.95 * strength * (1.0 - 0.80 * screentone);
        float lOut = clamp(luma(leveled) + detail * sharpGain, 0.0, 1.0);
        float lDiff = lOut - luma(leveled);
        float3 finalCol = clamp(leveled + float3(lDiff), 0.0, 1.0);
        outTex.write(float4(finalCol, 1.0), gid);
    }

    // -------------------------------------------------------------------------
    // YCbCr Photo Polish (2-Pass): Bilateral Chroma Denoise + Y-Only Anti-Ringing Detail
    // -------------------------------------------------------------------------

    kernel void photo_ycbcr_p1(
        texture2d<float, access::sample> inTex [[texture(0)]],
        texture2d<float, access::write> outTex [[texture(1)]],
        uint2 gid [[thread_position_in_grid]]
    ) {
        uint w = outTex.get_width();
        uint h = outTex.get_height();
        if (gid.x >= w || gid.y >= h) return;
        constexpr sampler s(coord::normalized, address::clamp_to_edge, filter::linear);
        float2 uv = (float2(gid) + 0.5) / float2(w, h);
        float2 texel = 1.0 / float2(inTex.get_width(), inTex.get_height());

        float3 centerRGB = inTex.sample(s, uv).rgb;
        float3 cYCC = rgb2ycbcr(centerRGB);

        // 5x5 bilateral chroma denoise + thresholded subtle luminance smoothing
        float2 chromaSum = cYCC.yz * 1.5;
        float chromaW = 1.5;
        float ySum = cYCC.x * 1.8;
        float yW = 1.8;

        for (int dy = -2; dy <= 2; dy++) {
            for (int dx = -2; dx <= 2; dx++) {
                if (dx == 0 && dy == 0) continue;
                float3 nbYCC = rgb2ycbcr(inTex.sample(s, uv + float2(float(dx), float(dy)) * texel).rgb);
                float dY = nbYCC.x - cYCC.x;
                float2 dC = nbYCC.yz - cYCC.yz;
                float wSpat = exp(-float(dx * dx + dy * dy) / 4.5);
                float wC = wSpat * exp(-(dY * dY) / 0.018 - dot(dC, dC) / 0.012);
                chromaSum += nbYCC.yz * wC;
                chromaW += wC;

                // Only smooth micro-grain on luminance where luma difference is small
                float wLum = wSpat * exp(-(dY * dY) / 0.0012);
                ySum += nbYCC.x * wLum;
                yW += wLum;
            }
        }
        float3 cleanYCC = float3(ySum / yW, chromaSum / chromaW);
        outTex.write(float4(cleanYCC, cYCC.x), gid);
    }

    kernel void photo_ycbcr_p2(
        texture2d<float, access::sample> featTex [[texture(0)]],
        texture2d<float, access::write> outTex [[texture(1)]],
        constant float &strength [[buffer(0)]],
        uint2 gid [[thread_position_in_grid]]
    ) {
        uint w = outTex.get_width();
        uint h = outTex.get_height();
        if (gid.x >= w || gid.y >= h) return;
        constexpr sampler s(coord::normalized, address::clamp_to_edge, filter::linear);
        float2 uv = (float2(gid) + 0.5) / float2(w, h);
        float2 texel = 1.0 / float2(featTex.get_width(), featTex.get_height());

        float4 center = featTex.sample(s, uv);
        float yClean = center.x;
        float yOrig = center.w;
        float2 cbcr = center.yz;
        float3 rgbClean = ycbcr2rgb(float3(yOrig, cbcr));
        float skin = skin_likelihood(rgbClean);

        float y10 = featTex.sample(s, uv + float2(0.0, -texel.y)).x;
        float y01 = featTex.sample(s, uv + float2(-texel.x, 0.0)).x;
        float y21 = featTex.sample(s, uv + float2(texel.x, 0.0)).x;
        float y12 = featTex.sample(s, uv + float2(0.0, texel.y)).x;
        float y00 = featTex.sample(s, uv + float2(-texel.x, -texel.y)).x;
        float y20 = featTex.sample(s, uv + float2(texel.x, -texel.y)).x;
        float y02 = featTex.sample(s, uv + float2(-texel.x, texel.y)).x;
        float y22 = featTex.sample(s, uv + float2(texel.x, texel.y)).x;

        // Luminance-only anti-ringing micro-contrast (zero color fringing, damped on skin)
        float minY = min(min(min(y10, y01), min(y21, y12)), min(yClean, min(min(y00, y20), min(y02, y22))));
        float maxY = max(max(max(y10, y01), max(y21, y12)), max(yClean, max(max(y00, y20), max(y02, y22))));
        float blur1 = (y10 + y01 + y21 + y12) * 0.25;
        float yq1 = featTex.sample(s, uv + float2(-2.0 * texel.x, 0.0)).x;
        float yq2 = featTex.sample(s, uv + float2(2.0 * texel.x, 0.0)).x;
        float yq3 = featTex.sample(s, uv + float2(0.0, -2.0 * texel.y)).x;
        float yq4 = featTex.sample(s, uv + float2(0.0, 2.0 * texel.y)).x;
        float blur2 = (yq1 + yq2 + yq3 + yq4) * 0.25;

        float fineDetail = yOrig - blur1;
        float localClarity = yClean - blur2;
        float fineGain = mix(0.65, 0.20, skin) * strength;
        float clarityGain = mix(0.30, 0.10, skin) * strength;

        // Blend toward smoothed luminance only in smooth dark noise areas to suppress grain
        float baseY = mix(yClean, yOrig, smoothstep(0.015, 0.06, abs(yOrig - blur1)));
        float ySharp = clamp(baseY + fineDetail * fineGain + localClarity * clarityGain, minY - 0.12, maxY + 0.12);

        // Portrait-safe shadow lift & gentle perceptual curve
        float shadowLift = smoothstep(0.28, 0.02, ySharp) * 0.032 * strength;
        float yLift = clamp(ySharp + shadowLift, 0.0, 1.0);
        float yCurve = yLift * yLift * (3.0 - 2.0 * yLift);
        float yFinal = clamp(mix(yLift, yCurve, clamp(0.14 * strength, 0.0, 0.24)), 0.0, 1.0);

        // Smart vibrance purely in CbCr protecting skin tones & already saturated pixels
        float cMag = length(cbcr - 0.5);
        float vibScale = 1.0 + (1.0 - smoothstep(0.10, 0.34, cMag)) * (1.0 - 0.72 * skin) * 0.16 * strength;
        float2 finalCbCr = clamp((cbcr - 0.5) * vibScale + 0.5, 0.0, 1.0);

        float3 outRGB = ycbcr2rgb(float3(yFinal, finalCbCr));
        outTex.write(float4(outRGB, 1.0), gid);
    }
    """

    private init() {
        cache.countLimit = 28
        cache.totalCostLimit = 128 * 1024 * 1024
        guard let dev = MTLCreateSystemDefaultDevice(),
              let q = dev.makeCommandQueue() else {
            NSLog("[MetalImageEnhancer] Metal device or queue unavailable")
            self.device = nil
            self.queue = nil
            self.a4kConv0 = nil
            self.a4kConv1 = nil
            self.a4kConv2 = nil
            self.a4kConv3 = nil
            self.mangaPass1 = nil
            self.mangaPass2 = nil
            self.photoPass1 = nil
            self.photoPass2 = nil
            return
        }
        do {
            let lib = try dev.makeLibrary(source: Self.shaderSource, options: nil)
            self.device = dev
            self.queue = q
            self.a4kConv0 = lib.makeFunction(name: "a4k_conv0").flatMap { try? dev.makeComputePipelineState(function: $0) }
            self.a4kConv1 = lib.makeFunction(name: "a4k_conv1").flatMap { try? dev.makeComputePipelineState(function: $0) }
            self.a4kConv2 = lib.makeFunction(name: "a4k_conv2").flatMap { try? dev.makeComputePipelineState(function: $0) }
            self.a4kConv3 = lib.makeFunction(name: "a4k_conv3_out").flatMap { try? dev.makeComputePipelineState(function: $0) }
            self.mangaPass1 = lib.makeFunction(name: "manga_cleanse_p1").flatMap { try? dev.makeComputePipelineState(function: $0) }
            self.mangaPass2 = lib.makeFunction(name: "manga_cleanse_p2").flatMap { try? dev.makeComputePipelineState(function: $0) }
            self.photoPass1 = lib.makeFunction(name: "photo_ycbcr_p1").flatMap { try? dev.makeComputePipelineState(function: $0) }
            self.photoPass2 = lib.makeFunction(name: "photo_ycbcr_p2").flatMap { try? dev.makeComputePipelineState(function: $0) }
        } catch {
            NSLog("[MetalImageEnhancer] Shader compilation failed: %@", String(describing: error))
            self.device = nil
            self.queue = nil
            self.a4kConv0 = nil
            self.a4kConv1 = nil
            self.a4kConv2 = nil
            self.a4kConv3 = nil
            self.mangaPass1 = nil
            self.mangaPass2 = nil
            self.photoPass1 = nil
            self.photoPass2 = nil
        }

        modelObserver = NotificationCenter.default.addObserver(
            forName: .enhanceModelsDidChange,
            object: nil,
            queue: nil
        ) { [weak self] _ in
            self?.clearCache()
        }
    }

    func clearCache() {
        cache.removeAllObjects()
    }

    private static func makeFullKey(
        cacheKey: String,
        mode: ReaderEnhanceMode,
        engine: ReaderEnhanceEngine,
        strength: ReaderEnhanceStrength,
        autoCrop: Bool
    ) -> String {
        "\(mode.rawValue)|\(engine.rawValue)|\(strength.rawValue)|\(autoCrop ? 1 : 0)|\(cacheKey)"
    }

    private static func imageCost(_ image: UIImage) -> Int {
        if let cg = image.cgImage {
            return max(1, cg.bytesPerRow * cg.height)
        }
        let w = Int(image.size.width * image.scale)
        let h = Int(image.size.height * image.scale)
        return max(1, w * h * 4)
    }

    func cachedResult(
        cacheKey: String,
        mode: ReaderEnhanceMode,
        engine: ReaderEnhanceEngine = .ai,
        strength: ReaderEnhanceStrength,
        autoCrop: Bool
    ) -> UIImage? {
        if mode == .off && !autoCrop { return nil }
        let fullKey = Self.makeFullKey(
            cacheKey: cacheKey,
            mode: mode,
            engine: engine,
            strength: strength,
            autoCrop: autoCrop
        ) as NSString
        return cache.object(forKey: fullKey)
    }

    /// 串行低抢占异步增强：可见页优先、同 key 去重、离屏任务可取消，避免滚动期间多个 ANE/Metal 任务争抢造成掉帧。
    func processAsync(
        image: UIImage,
        cacheKey: String,
        mode: ReaderEnhanceMode,
        engine: ReaderEnhanceEngine = .ai,
        strength: ReaderEnhanceStrength = .standard,
        autoCrop: Bool,
        highPriority: Bool = true
    ) async -> UIImage? {
        if mode == .off && !autoCrop { return image }
        let fullKey = Self.makeFullKey(
            cacheKey: cacheKey,
            mode: mode,
            engine: engine,
            strength: strength,
            autoCrop: autoCrop
        )
        if let hit = cache.object(forKey: fullKey as NSString) { return hit }
        if Task.isCancelled { return nil }

        let waiterID = UUID()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { (cont: CheckedContinuation<UIImage?, Never>) in
                stateLock.lock()
                if Task.isCancelled {
                    stateLock.unlock()
                    cont.resume(returning: nil)
                    return
                }
                if let hit = cache.object(forKey: fullKey as NSString) {
                    stateLock.unlock()
                    cont.resume(returning: hit)
                    return
                }
                if let existing = activeJobsByKey[fullKey] {
                    if highPriority { existing.highPriority = true }
                    existing.continuations.append((waiterID, cont))
                    stateLock.unlock()
                    return
                }
                let job = QueuedJob(
                    key: fullKey,
                    image: image,
                    mode: mode,
                    engine: engine,
                    strength: strength,
                    autoCrop: autoCrop,
                    highPriority: highPriority
                )
                job.continuations.append((waiterID, cont))
                activeJobsByKey[fullKey] = job
                pendingJobs.append(job)
                let shouldKick = !isDraining
                if shouldKick { isDraining = true }
                stateLock.unlock()

                if shouldKick {
                    workQueue.async { [weak self] in
                        self?.drainLoop()
                    }
                }
            }
        } onCancel: { [weak self] in
            self?.cancelWaiter(key: fullKey, waiterID: waiterID)
        }
    }

    private func cancelWaiter(key: String, waiterID: UUID) {
        var cancelledCont: CheckedContinuation<UIImage?, Never>?
        stateLock.lock()
        if let job = activeJobsByKey[key],
           let idx = job.continuations.firstIndex(where: { $0.id == waiterID }) {
            cancelledCont = job.continuations.remove(at: idx).cont
            if job.continuations.isEmpty,
               let pendingIdx = pendingJobs.firstIndex(where: { $0 === job }) {
                pendingJobs.remove(at: pendingIdx)
                activeJobsByKey.removeValue(forKey: key)
            }
        }
        stateLock.unlock()
        cancelledCont?.resume(returning: nil)
    }

    private func drainLoop() {
        while true {
            stateLock.lock()
            let nextIdx = pendingJobs.firstIndex(where: { $0.highPriority }) ?? (pendingJobs.isEmpty ? nil : 0)
            guard let idx = nextIdx else {
                isDraining = false
                stateLock.unlock()
                return
            }
            let job = pendingJobs.remove(at: idx)
            if job.continuations.isEmpty {
                activeJobsByKey.removeValue(forKey: job.key)
                stateLock.unlock()
                continue
            }
            stateLock.unlock()

            let output = autoreleasepool {
                self.processSync(
                    image: job.image,
                    fullKey: job.key,
                    mode: job.mode,
                    engine: job.engine,
                    strength: job.strength,
                    autoCrop: job.autoCrop
                )
            }

            stateLock.lock()
            let waiters = job.continuations
            job.continuations.removeAll()
            activeJobsByKey.removeValue(forKey: job.key)
            stateLock.unlock()

            for waiter in waiters {
                waiter.cont.resume(returning: output)
            }
        }
    }

    func process(
        image: UIImage,
        cacheKey: String,
        mode: ReaderEnhanceMode,
        engine: ReaderEnhanceEngine = .ai,
        strength: ReaderEnhanceStrength = .standard,
        autoCrop: Bool
    ) -> UIImage {
        if mode == .off && !autoCrop { return image }
        let fullKey = Self.makeFullKey(
            cacheKey: cacheKey,
            mode: mode,
            engine: engine,
            strength: strength,
            autoCrop: autoCrop
        )
        return processSync(
            image: image,
            fullKey: fullKey,
            mode: mode,
            engine: engine,
            strength: strength,
            autoCrop: autoCrop
        )
    }

    private func processSync(
        image: UIImage,
        fullKey: String,
        mode: ReaderEnhanceMode,
        engine: ReaderEnhanceEngine,
        strength: ReaderEnhanceStrength,
        autoCrop: Bool
    ) -> UIImage {
        if let hit = cache.object(forKey: fullKey as NSString) { return hit }

        var working = image
        var didTransform = false
        if autoCrop, let cropped = detectAndCrop(working) {
            working = cropped
            didTransform = true
        }

        if mode != .off {
            var aiApplied = false
            if engine == .ai,
               let aiResult = CoreMLSuperResEngine.shared.enhance(
                   image: working,
                   modeKey: mode.rawValue,
                   strengthFactor: strength.factor
               ) {
                working = aiResult
                didTransform = true
                aiApplied = true
                if mode == .manga,
                   let cleansed = runMetal(working, mode: .manga, strengthFactor: strength.factor * 0.65) {
                    working = cleansed
                }
            }
            if !aiApplied, let enhanced = runMetal(working, mode: mode, strengthFactor: strength.factor) {
                working = enhanced
                didTransform = true
            } else if didTransform {
                working = working.preparingForDisplay() ?? working
            }
        } else if didTransform {
            working = working.preparingForDisplay() ?? working
        }
        cache.setObject(working, forKey: fullKey as NSString, cost: Self.imageCost(working))
        return working
    }

    private func detectAndCrop(_ image: UIImage) -> UIImage? {
        guard let cg = image.cgImage else { return nil }
        let natW = cg.width
        let natH = cg.height
        guard natW >= 80, natH >= 80 else { return nil }

        let scale = min(1.0, 256.0 / Double(max(natW, natH)))
        let sw = max(16, Int(Double(natW) * scale))
        let sh = max(16, Int(Double(natH) * scale))
        var pixels = [UInt8](repeating: 0, count: sw * sh * 4)
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: &pixels,
            width: sw,
            height: sh,
            bitsPerComponent: 8,
            bytesPerRow: sw * 4,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: sw, height: sh))

        func lum(_ idx: Int) -> Double {
            0.299 * Double(pixels[idx]) + 0.587 * Double(pixels[idx + 1]) + 0.114 * Double(pixels[idx + 2])
        }
        func chroma(_ idx: Int) -> Int {
            let r = Int(pixels[idx]), g = Int(pixels[idx + 1]), b = Int(pixels[idx + 2])
            return max(r, max(g, b)) - min(r, min(g, b))
        }

        let corners = [0, (sw - 1) * 4, (sh - 1) * sw * 4, ((sh - 1) * sw + (sw - 1)) * 4]
        let avgCorner = corners.reduce(0.0) { $0 + lum($1) } / 4.0
        let darkMode = avgCorner < 22
        let lightMode = avgCorner > 236
        if !darkMode && !lightMode { return nil }

        func isBorder(_ idx: Int) -> Bool {
            let l = lum(idx)
            let ch = chroma(idx)
            return darkMode ? (l < 18 && ch < 16) : (l > 240 && ch < 18)
        }

        let maxX = Int(Double(sw) * 0.18)
        let maxY = Int(Double(sh) * 0.18)

        func rowIsBorder(_ y: Int) -> Bool {
            var cnt = 0
            for x in 0..<sw where isBorder((y * sw + x) * 4) { cnt += 1 }
            return Double(cnt) / Double(sw) > 0.96
        }
        func colIsBorder(_ x: Int, _ y0: Int, _ y1: Int) -> Bool {
            var cnt = 0
            let h = max(1, y1 - y0)
            for y in y0..<y1 where isBorder((y * sw + x) * 4) { cnt += 1 }
            return Double(cnt) / Double(h) > 0.96
        }

        var top = 0; while top < maxY && rowIsBorder(top) { top += 1 }
        var bottom = sh - 1; while bottom > sh - 1 - maxY && rowIsBorder(bottom) { bottom -= 1 }
        var left = 0; while left < maxX && colIsBorder(left, top, bottom + 1) { left += 1 }
        var right = sw - 1; while right > sw - 1 - maxX && colIsBorder(right, top, bottom + 1) { right -= 1 }

        if left < 2 && right > sw - 3 && top < 2 && bottom > sh - 3 { return nil }

        let rx = Int(Double(left) / Double(sw) * Double(natW))
        let ry = Int(Double(top) / Double(sh) * Double(natH))
        let rw = max(64, Int(Double(right - left + 1) / Double(sw) * Double(natW)))
        let rh = max(64, Int(Double(bottom - top + 1) / Double(sh) * Double(natH)))
        let rect = CGRect(x: rx, y: ry, width: min(natW - rx, rw), height: min(natH - ry, rh))
        guard let outCG = cg.cropping(to: rect) else { return nil }
        return UIImage(cgImage: outCG, scale: image.scale, orientation: image.imageOrientation)
    }

    private func makeRGBATexture(dev: MTLDevice, cg: CGImage) -> MTLTexture? {
        let srcW = cg.width
        let srcH = cg.height
        var inBytes = [UInt8](repeating: 0, count: srcW * srcH * 4)
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        guard let inCtx = CGContext(
            data: &inBytes,
            width: srcW,
            height: srcH,
            bitsPerComponent: 8,
            bytesPerRow: srcW * 4,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }
        inCtx.draw(cg, in: CGRect(x: 0, y: 0, width: srcW, height: srcH))
        let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Unorm, width: srcW, height: srcH, mipmapped: false)
        desc.usage = [.shaderRead]
        guard let tex = dev.makeTexture(descriptor: desc) else { return nil }
        tex.replace(region: MTLRegionMake2D(0, 0, srcW, srcH), mipmapLevel: 0, withBytes: inBytes, bytesPerRow: srcW * 4)
        return tex
    }

    private func makeFloatTex(dev: MTLDevice, width: Int, height: Int) -> MTLTexture? {
        let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba16Float, width: width, height: height, mipmapped: false)
        desc.usage = [.shaderWrite, .shaderRead]
        desc.storageMode = .private
        return dev.makeTexture(descriptor: desc)
    }

    private func dispatch2D(_ enc: MTLComputeCommandEncoder, _ pipeline: MTLComputePipelineState, _ width: Int, _ height: Int) {
        enc.setComputePipelineState(pipeline)
        let tgW = pipeline.threadExecutionWidth
        let tgH = max(1, pipeline.maxTotalThreadsPerThreadgroup / tgW)
        enc.dispatchThreads(
            MTLSize(width: width, height: height, depth: 1),
            threadsPerThreadgroup: MTLSize(width: tgW, height: tgH, depth: 1)
        )
    }

    private func runMetal(_ image: UIImage, mode: ReaderEnhanceMode, strengthFactor: Float) -> UIImage? {
        guard let dev = device, let queue = queue, let cg = image.cgImage else { return nil }

        let srcW = cg.width
        let srcH = cg.height
        let maxSrc = max(srcW, srcH)
        // 分辨率保护：绝不再把高清原图降采样压缩；小图可平滑放至适配 15PM 屏高
        let maxDim = 4096
        let scale: Double
        if (mode == .anime || mode == .manga) && maxSrc < 1400 {
            scale = min(1.35, 1680.0 / Double(maxSrc))
        } else {
            scale = min(1.0, Double(maxDim) / Double(maxSrc))
        }
        let outW = max(1, Int((Double(srcW) * scale).rounded()))
        let outH = max(1, Int((Double(srcH) * scale).rounded()))

        guard let inTex = makeRGBATexture(dev: dev, cg: cg) else { return nil }
        let outDesc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Unorm, width: outW, height: outH, mipmapped: false)
        outDesc.usage = [.shaderWrite, .shaderRead]
        guard let outTex = dev.makeTexture(descriptor: outDesc),
              let cmdBuf = queue.makeCommandBuffer() else { return nil }

        var strengthVal = strengthFactor

        switch mode {
        case .off:
            return image
        case .anime:
            guard let p0 = a4kConv0, let p1 = a4kConv1, let p2 = a4kConv2, let p3 = a4kConv3,
                  let texA = makeFloatTex(dev: dev, width: outW, height: outH),
                  let texB = makeFloatTex(dev: dev, width: outW, height: outH) else { return nil }
            var mixAmt = min(1.30, max(0.65, 0.72 + (strengthFactor - 0.65) * 0.65))
            if let enc = cmdBuf.makeComputeCommandEncoder() {
                enc.setTexture(inTex, index: 0); enc.setTexture(texA, index: 1); dispatch2D(enc, p0, outW, outH)
                enc.setTexture(texA, index: 0); enc.setTexture(texB, index: 1); dispatch2D(enc, p1, outW, outH)
                enc.setTexture(texB, index: 0); enc.setTexture(texA, index: 1); dispatch2D(enc, p2, outW, outH)
                enc.setTexture(inTex, index: 0); enc.setTexture(texA, index: 1); enc.setTexture(outTex, index: 2)
                enc.setBytes(&mixAmt, length: MemoryLayout<Float>.size, index: 0)
                dispatch2D(enc, p3, outW, outH)
                enc.endEncoding()
            }
        case .manga:
            guard let p1 = mangaPass1, let p2 = mangaPass2,
                  let texA = makeFloatTex(dev: dev, width: outW, height: outH) else { return nil }
            if let enc = cmdBuf.makeComputeCommandEncoder() {
                enc.setTexture(inTex, index: 0); enc.setTexture(texA, index: 1); dispatch2D(enc, p1, outW, outH)
                enc.setTexture(inTex, index: 0); enc.setTexture(texA, index: 1); enc.setTexture(outTex, index: 2)
                enc.setBytes(&strengthVal, length: MemoryLayout<Float>.size, index: 0)
                dispatch2D(enc, p2, outW, outH)
                enc.endEncoding()
            }
        case .photo:
            guard let p1 = photoPass1, let p2 = photoPass2,
                  let texA = makeFloatTex(dev: dev, width: outW, height: outH) else { return nil }
            if let enc = cmdBuf.makeComputeCommandEncoder() {
                enc.setTexture(inTex, index: 0); enc.setTexture(texA, index: 1); dispatch2D(enc, p1, outW, outH)
                enc.setTexture(texA, index: 0); enc.setTexture(outTex, index: 1)
                enc.setBytes(&strengthVal, length: MemoryLayout<Float>.size, index: 0)
                dispatch2D(enc, p2, outW, outH)
                enc.endEncoding()
            }
        }

        cmdBuf.commit()
        cmdBuf.waitUntilCompleted()

        let outBytesPerRow = outW * 4
        var outData = Data(count: outBytesPerRow * outH)
        outData.withUnsafeMutableBytes { rawBuf in
            if let base = rawBuf.baseAddress {
                outTex.getBytes(base, bytesPerRow: outBytesPerRow, from: MTLRegionMake2D(0, 0, outW, outH), mipmapLevel: 0)
            }
        }
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        guard let provider = CGDataProvider(data: outData as CFData),
              let outCG = CGImage(
                  width: outW,
                  height: outH,
                  bitsPerComponent: 8,
                  bitsPerPixel: 32,
                  bytesPerRow: outBytesPerRow,
                  space: colorSpace,
                  bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                  provider: provider,
                  decode: nil,
                  shouldInterpolate: true,
                  intent: .defaultIntent
              ) else { return nil }
        let ui = UIImage(cgImage: outCG)
        return ui.preparingForDisplay() ?? ui
    }
}

// MARK: - Standalone Zero-Chrome Minimalist Comic & Gallery Reader

struct ComicReaderChapterItem: Identifiable, Hashable {
    let id: String
    let title: String
    let active: Bool
}

struct ComicGalleryReaderView: View {
    let kind: ReaderKind
    let title: String
    let sources: [ReaderPageSource]
    var initialPage: Int = 0
    var chapters: [ComicReaderChapterItem] = []
    var onSelectChapter: ((String) -> Void)? = nil
    var onDismiss: (() -> Void)? = nil

    init(
        kind: ReaderKind,
        title: String,
        sources: [ReaderPageSource],
        initialPage: Int = 0,
        chapters: [ComicReaderChapterItem] = [],
        onSelectChapter: ((String) -> Void)? = nil,
        onDismiss: (() -> Void)? = nil
    ) {
        self.kind = kind
        self.title = title
        self.sources = sources
        self.initialPage = initialPage
        self.chapters = chapters
        self.onSelectChapter = onSelectChapter
        self.onDismiss = onDismiss
        let clamped = sources.isEmpty ? 0 : min(max(0, initialPage), sources.count - 1)
        _currentIndex = State(initialValue: clamped)
        _sliderValue = State(initialValue: Double(clamped + 1))
    }

    init(
        kind: ReaderKind,
        title: String,
        pageURLs: [URL],
        initialPage: Int = 0,
        chapters: [ComicReaderChapterItem] = [],
        onSelectChapter: ((String) -> Void)? = nil,
        onDismiss: (() -> Void)? = nil
    ) {
        self.init(
            kind: kind,
            title: title,
            sources: pageURLs.map { .url($0) },
            initialPage: initialPage,
            chapters: chapters,
            onSelectChapter: onSelectChapter,
            onDismiss: onDismiss
        )
    }

    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var modelManager = EnhanceModelManager.shared

    @State private var readMode: ReaderLayoutMode = .strip
    @State private var enhanceMode: ReaderEnhanceMode = .off
    @State private var enhanceEngine: ReaderEnhanceEngine = .ai
    @State private var enhanceStrength: ReaderEnhanceStrength = .standard
    @State private var autoCrop: Bool = false
    @State private var warmBg: Bool = false

    @State private var currentIndex: Int = 0
    @State private var sliderValue: Double = 1
    @State private var chromeVisible: Bool = false
    @State private var activePopover: PopoverKind? = nil
    @State private var peekingOriginal: Bool = false
    @State private var splitCompare: Bool = false
    @State private var splitRatio: CGFloat = 0.5
    @State private var currentZoomScale: CGFloat = 1.0

    // Strip mode pinch-to-zoom & pan state
    @State private var stripZoom: CGFloat = 1.0
    @State private var stripBaseZoom: CGFloat = 1.0
    @State private var stripPan: CGSize = .zero
    @State private var stripBasePan: CGSize = .zero

    private enum PopoverKind { case mode, enhance, display, chapters }

    private var prefsPrefix: String { "pml.ios.reader.\(kind.rawValue)." }

    /// 仅在打开「画质增强」设置面板时才允许长按对比原图，平时阅读不误触
    private var canPeekOriginal: Bool {
        chromeVisible && activePopover == .enhance && (enhanceMode != .off || autoCrop)
    }

    private var prefetchTaskKey: String {
        "\(currentIndex)|\(enhanceMode.rawValue)|\(enhanceEngine.rawValue)|\(enhanceStrength.rawValue)|\(autoCrop ? 1 : 0)|\(modelManager.allReady ? 1 : 0)"
    }

    var body: some View {
        ZStack {
            (warmBg ? Color(red: 0.96, green: 0.95, blue: 0.92) : Color.black)
                .ignoresSafeArea()

            if sources.isEmpty {
                ProgressView("加载页面中…")
                    .tint(.white)
                    .foregroundStyle(.secondary)
            } else if readMode == .strip {
                stripCanvas
            } else {
                pagedCanvas
            }

            // 极淡角落页码（沉浸态）
            if !chromeVisible && !sources.isEmpty {
                VStack {
                    Spacer()
                    HStack {
                        Spacer()
                        Text("\(currentIndex + 1) / \(sources.count)")
                            .font(.system(size: 11, weight: .semibold, design: .rounded))
                            .foregroundStyle(warmBg ? Color.black.opacity(0.42) : Color.white.opacity(0.42))
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background((warmBg ? Color.white : Color.black).opacity(0.32), in: Capsule())
                            .padding(.trailing, 12)
                            .padding(.bottom, 8)
                    }
                }
                .allowsHitTesting(false)
            }

            // 长按原图对比胶囊
            if peekingOriginal {
                VStack {
                    Text("原图对比中")
                        .font(.caption.bold())
                        .foregroundStyle(.white)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 6)
                        .background(Color.black.opacity(0.78), in: Capsule())
                        .overlay(Capsule().stroke(Color.cyan.opacity(0.65), lineWidth: 1))
                        .padding(.top, 56)
                    Spacer()
                }
                .allowsHitTesting(false)
                .transition(.opacity)
            }

            // 唤出态：毛玻璃顶栏 + 轻量设置弹层 + 毛玻璃底栏
            if chromeVisible {
                VStack(spacing: 0) {
                    topBar
                    Spacer()
                    if let pop = activePopover {
                        popoverCard(pop)
                            .padding(.horizontal, 16)
                            .padding(.bottom, 10)
                            .transition(.move(edge: .bottom).combined(with: .opacity))
                    }
                    bottomBar
                }
                .transition(.opacity)
            }
        }
        .statusBarHidden(!chromeVisible)
        .onAppear { loadPrefs() }
        .task { await modelManager.refreshStatus(client: model.apiClient) }
        .task(id: prefetchTaskKey) {
            await prefetchNeighbors(around: currentIndex)
        }
        .onChange(of: activePopover) { _, newVal in
            if newVal != .enhance { peekingOriginal = false }
        }
        .onChange(of: chromeVisible) { _, vis in
            if vis {
                sliderValue = Double(currentIndex + 1)
            } else {
                peekingOriginal = false
            }
        }
    }

    private var stripCanvas: some View {
        GeometryReader { geo in
            ScrollViewReader { proxy in
                ScrollView(stripZoom > 1.04 ? [] : .vertical) {
                    LazyVStack(spacing: 0) {
                        ForEach(Array(sources.enumerated()), id: \.element.id) { idx, src in
                            EnhancedReaderPageView(
                                source: src,
                                enhanceMode: peekingOriginal ? .off : enhanceMode,
                                enhanceEngine: enhanceEngine,
                                enhanceStrength: enhanceStrength,
                                autoCrop: peekingOriginal ? false : autoCrop,
                                animateReveal: false,
                                splitCompare: splitCompare && !peekingOriginal && (enhanceMode != .off || autoCrop),
                                splitRatio: $splitRatio
                            )
                            .equatable()
                            .id(idx)
                            .onAppear {
                                if currentIndex != idx {
                                    currentIndex = idx
                                    if chromeVisible {
                                        sliderValue = Double(idx + 1)
                                    }
                                }
                            }
                        }
                    }
                    .scaleEffect(stripZoom, anchor: .center)
                    .offset(stripPan)
                }
                .contentShape(Rectangle())
                .simultaneousGesture(
                    MagnificationGesture()
                        .onChanged { value in
                            let next = min(4.0, max(1.0, stripBaseZoom * value))
                            stripZoom = next
                            if next <= 1.02 {
                                stripPan = .zero
                            }
                        }
                        .onEnded { _ in
                            if stripZoom <= 1.05 {
                                withAnimation(.easeOut(duration: 0.18)) {
                                    stripZoom = 1.0
                                    stripBaseZoom = 1.0
                                    stripPan = .zero
                                    stripBasePan = .zero
                                }
                            } else {
                                stripBaseZoom = stripZoom
                            }
                        }
                )
                .simultaneousGesture(
                    DragGesture(minimumDistance: 6)
                        .onChanged { value in
                            guard stripZoom > 1.05 else { return }
                            let maxX = geo.size.width * (stripZoom - 1.0) * 0.55
                            let maxY = geo.size.height * (stripZoom - 1.0) * 0.65
                            stripPan = CGSize(
                                width: min(maxX, max(-maxX, stripBasePan.width + value.translation.width)),
                                height: min(maxY, max(-maxY, stripBasePan.height + value.translation.height))
                            )
                        }
                        .onEnded { _ in
                            stripBasePan = stripPan
                        },
                    including: stripZoom > 1.05 ? .all : .subviews
                )
                .onTapGesture(count: 2) {
                    withAnimation(.easeInOut(duration: 0.22)) {
                        if stripZoom > 1.1 {
                            stripZoom = 1.0
                            stripBaseZoom = 1.0
                            stripPan = .zero
                            stripBasePan = .zero
                        } else {
                            stripZoom = 2.2
                            stripBaseZoom = 2.2
                        }
                    }
                }
                .onTapGesture {
                    withAnimation(.easeInOut(duration: 0.2)) {
                        if activePopover != nil {
                            activePopover = nil
                        } else {
                            chromeVisible.toggle()
                        }
                    }
                }
                .simultaneousGesture(
                    LongPressGesture(minimumDuration: 0.25)
                        .sequenced(before: DragGesture(minimumDistance: 0))
                        .onChanged { phase in
                            guard canPeekOriginal else { return }
                            if case .second(true, _) = phase {
                                peekingOriginal = true
                            }
                        }
                        .onEnded { _ in
                            peekingOriginal = false
                        },
                    including: canPeekOriginal ? .all : .subviews
                )
                .onChange(of: sliderValue) { _, newVal in
                    let target = max(0, min(sources.count - 1, Int(newVal) - 1))
                    if abs(target - currentIndex) > 1 {
                        proxy.scrollTo(target, anchor: .top)
                    }
                }
                .onAppear {
                    if initialPage > 0, initialPage < sources.count {
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
                            proxy.scrollTo(initialPage, anchor: .top)
                        }
                    }
                }
            }
        }
    }

    private var pagedCanvas: some View {
        TabView(selection: $currentIndex) {
            if readMode == .double {
                ForEach(doublePageStarts, id: \.self) { startIdx in
                    HStack(spacing: 2) {
                        EnhancedReaderPageView(
                            source: sources[startIdx],
                            enhanceMode: peekingOriginal ? .off : enhanceMode,
                            enhanceEngine: enhanceEngine,
                            enhanceStrength: enhanceStrength,
                            autoCrop: peekingOriginal ? false : autoCrop
                        )
                        if startIdx + 1 < sources.count {
                            EnhancedReaderPageView(
                                source: sources[startIdx + 1],
                                enhanceMode: peekingOriginal ? .off : enhanceMode,
                                enhanceEngine: enhanceEngine,
                                enhanceStrength: enhanceStrength,
                                autoCrop: peekingOriginal ? false : autoCrop
                            )
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .contentShape(Rectangle())
                    .onTapGesture { toggleChromeOrClosePopover() }
                    .tag(startIdx)
                }
            } else {
                ForEach(Array(sources.enumerated()), id: \.element.id) { idx, src in
                    ZoomableReaderPageView(
                        source: src,
                        enhanceMode: peekingOriginal ? .off : enhanceMode,
                        enhanceEngine: enhanceEngine,
                        enhanceStrength: enhanceStrength,
                        autoCrop: peekingOriginal ? false : autoCrop,
                        warmBg: warmBg,
                        canLongPress: canPeekOriginal,
                        splitCompare: splitCompare && !peekingOriginal && (enhanceMode != .off || autoCrop),
                        splitRatio: $splitRatio,
                        onSingleTap: { toggleChromeOrClosePopover() },
                        onLongPressChanged: { pressing in
                            if canPeekOriginal {
                                peekingOriginal = pressing
                            } else if !pressing {
                                peekingOriginal = false
                            }
                        },
                        onZoomScaleChanged: { scale in
                            currentZoomScale = scale
                        }
                    )
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .tag(idx)
                }
            }
        }
        .tabViewStyle(.page(indexDisplayMode: .never))
        .environment(\.layoutDirection, readMode == .manga ? .rightToLeft : .leftToRight)
        .onChange(of: currentIndex) { _, newVal in
            sliderValue = Double(newVal + 1)
            currentZoomScale = 1.0
        }
    }

    private var doublePageStarts: [Int] {
        stride(from: 0, to: sources.count, by: 2).map { $0 }
    }

    private func toggleChromeOrClosePopover() {
        withAnimation(.easeInOut(duration: 0.2)) {
            if activePopover != nil {
                activePopover = nil
            } else {
                chromeVisible.toggle()
            }
        }
    }

    private var topBar: some View {
        HStack(spacing: 12) {
            Button {
                if let onDismiss { onDismiss() } else { dismiss() }
            } label: {
                Label("返回", systemImage: "chevron.left")
                    .font(.subheadline.weight(.semibold))
                    .padding(.horizontal, 11)
                    .padding(.vertical, 6)
                    .background(.white.opacity(0.12), in: Capsule())
            }
            Text(title)
                .font(.subheadline.weight(.bold))
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .center)
            if chapters.count > 1 {
                Button {
                    withAnimation(.easeInOut(duration: 0.18)) {
                        activePopover = activePopover == .chapters ? nil : .chapters
                    }
                } label: {
                    Label("目录", systemImage: "list.bullet")
                        .font(.subheadline.weight(.semibold))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(.white.opacity(0.12), in: Capsule())
                }
            } else {
                Color.clear.frame(width: 58, height: 1)
            }
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(.ultraThinMaterial)
    }

    private var bottomBar: some View {
        VStack(spacing: 10) {
            if sources.count > 1 {
                HStack(spacing: 10) {
                    Text("\(Int(sliderValue))")
                        .font(.caption.monospacedDigit())
                        .frame(minWidth: 30)
                    Slider(
                        value: $sliderValue,
                        in: 1...Double(max(1, sources.count)),
                        step: 1
                    ) { editing in
                        if !editing {
                            currentIndex = max(0, min(sources.count - 1, Int(sliderValue) - 1))
                        }
                    }
                    .tint(.cyan)
                    Text("\(sources.count)")
                        .font(.caption.monospacedDigit())
                        .frame(minWidth: 30)
                }
                .foregroundStyle(.white.opacity(0.85))
            }

            HStack(spacing: 10) {
                pillButton(title: readMode.shortLabel, icon: "book", active: activePopover == .mode) {
                    withAnimation(.easeInOut(duration: 0.18)) {
                        activePopover = activePopover == .mode ? nil : .mode
                    }
                }
                pillButton(title: enhanceMode.shortLabel, icon: "sparkles", active: activePopover == .enhance || enhanceMode != .off) {
                    withAnimation(.easeInOut(duration: 0.18)) {
                        activePopover = activePopover == .enhance ? nil : .enhance
                    }
                }
                pillButton(title: "显示", icon: "slider.horizontal.3", active: activePopover == .display || autoCrop) {
                    withAnimation(.easeInOut(duration: 0.18)) {
                        activePopover = activePopover == .display ? nil : .display
                    }
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 12)
        .padding(.bottom, 16)
        .background(.ultraThinMaterial)
    }

    private func pillButton(title: String, icon: String, active: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: icon)
                .font(.caption.weight(.semibold))
                .frame(maxWidth: .infinity)
                .padding(.vertical, 9)
                .background(active ? Color.cyan.opacity(0.28) : Color.white.opacity(0.1), in: RoundedRectangle(cornerRadius: 12))
                .foregroundStyle(active ? .cyan : .white)
        }
    }

    @ViewBuilder
    private func popoverCard(_ pop: PopoverKind) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            switch pop {
            case .mode:
                Text("阅读模式").font(.caption.bold()).foregroundStyle(.white.opacity(0.7))
                HStack(spacing: 6) {
                    ForEach(ReaderLayoutMode.allCases) { m in
                        Button(m.shortLabel) {
                            readMode = m
                            stripZoom = 1.0
                            stripBaseZoom = 1.0
                            stripPan = .zero
                            stripBasePan = .zero
                            savePrefs()
                            activePopover = nil
                        }
                        .font(.caption.weight(.semibold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 8)
                        .background(readMode == m ? Color.cyan.opacity(0.3) : Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 9))
                        .foregroundStyle(.white)
                    }
                }
            case .enhance:
                EnhanceControlPopoverContent(
                    enhanceMode: $enhanceMode,
                    enhanceEngine: $enhanceEngine,
                    enhanceStrength: $enhanceStrength,
                    splitCompare: $splitCompare,
                    autoCrop: autoCrop,
                    peekingOriginal: $peekingOriginal,
                    onPrefsChanged: { savePrefs() }
                )
            case .display:
                Toggle(isOn: $autoCrop) {
                    Text("智能切白边").font(.subheadline.weight(.semibold)).foregroundStyle(.white)
                }
                .tint(.cyan)
                .onChange(of: autoCrop) { _, _ in savePrefs() }

                HStack {
                    Text("画布背景").font(.subheadline.weight(.semibold)).foregroundStyle(.white)
                    Spacer()
                    HStack(spacing: 6) {
                        Button("纯黑") { warmBg = false; savePrefs() }
                            .font(.caption.weight(.semibold))
                            .padding(.horizontal, 12).padding(.vertical, 6)
                            .background(!warmBg ? Color.cyan.opacity(0.3) : Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
                            .foregroundStyle(.white)
                        Button("暖白") { warmBg = true; savePrefs() }
                            .font(.caption.weight(.semibold))
                            .padding(.horizontal, 12).padding(.vertical, 6)
                            .background(warmBg ? Color.cyan.opacity(0.3) : Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
                            .foregroundStyle(.white)
                    }
                }
            case .chapters:
                let activeIdx = chapters.firstIndex(where: \.active)
                HStack(spacing: 8) {
                    Text("章节目录 (\(chapters.count))")
                        .font(.caption.bold())
                        .foregroundStyle(.white.opacity(0.75))
                    Spacer()
                    if let idx = activeIdx, idx > 0 {
                        Button {
                            activePopover = nil
                            onSelectChapter?(chapters[idx - 1].id)
                        } label: {
                            Label("上一话", systemImage: "chevron.left")
                                .font(.caption2.weight(.semibold))
                                .padding(.horizontal, 8)
                                .padding(.vertical, 4)
                                .background(Color.white.opacity(0.14), in: Capsule())
                        }
                        .foregroundStyle(.white)
                    }
                    if let idx = activeIdx, idx + 1 < chapters.count {
                        Button {
                            activePopover = nil
                            onSelectChapter?(chapters[idx + 1].id)
                        } label: {
                            HStack(spacing: 3) {
                                Text("下一话")
                                Image(systemName: "chevron.right")
                            }
                            .font(.caption2.weight(.semibold))
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .background(Color.cyan.opacity(0.28), in: Capsule())
                        }
                        .foregroundStyle(.white)
                    }
                }
                ScrollView {
                    VStack(spacing: 6) {
                        ForEach(chapters) { ch in
                            Button {
                                activePopover = nil
                                onSelectChapter?(ch.id)
                            } label: {
                                HStack {
                                    Text(ch.title)
                                        .font(.caption.weight(.semibold))
                                        .lineLimit(1)
                                    Spacer()
                                    if ch.active {
                                        Image(systemName: "checkmark").font(.caption2)
                                    }
                                }
                                .padding(.horizontal, 10)
                                .padding(.vertical, 8)
                                .background(ch.active ? Color.cyan.opacity(0.28) : Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 9))
                                .foregroundStyle(.white)
                            }
                        }
                    }
                }
                .frame(maxHeight: 210)
            }
        }
        .padding(14)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 18))
        .overlay(RoundedRectangle(cornerRadius: 18).stroke(Color.white.opacity(0.14), lineWidth: 1))
    }

    private func prefetchNeighbors(around center: Int) async {
        // 轻微防抖：快速甩动翻页时自动取消旧预取，不堆积无效 GPU 任务
        try? await Task.sleep(for: .milliseconds(40))
        guard !Task.isCancelled else { return }

        let needEnhance = (enhanceMode != .off || autoCrop)
        let mode = enhanceMode
        let engine = enhanceEngine
        let strength = enhanceStrength
        let crop = autoCrop

        for offset in [1, 2, 3, -1] {
            guard !Task.isCancelled else { return }
            let idx = center + offset
            guard sources.indices.contains(idx) else { continue }
            let src = sources[idx]

            // 若目标增强版本已在缓存中，直接跳过
            if needEnhance,
               MetalImageEnhancer.shared.cachedResult(
                   cacheKey: src.cacheKey,
                   mode: mode,
                   engine: engine,
                   strength: strength,
                   autoCrop: crop
               ) != nil {
                continue
            }

            if case .comicArchivePage(let aid, let pIdx, _) = src,
               ComicDirectStore.shared.cachedImage(assetId: aid, index: pIdx) == nil {
                ComicDirectStore.shared.prefetch(assetId: aid, index: pIdx, model: model)
            }

            guard let raw = await ReaderSourceLoader.loadRaw(source: src, model: model) else { continue }
            guard !Task.isCancelled else { return }

            if needEnhance {
                _ = await MetalImageEnhancer.shared.processAsync(
                    image: raw,
                    cacheKey: src.cacheKey,
                    mode: mode,
                    engine: engine,
                    strength: strength,
                    autoCrop: crop,
                    highPriority: false
                )
            }
        }
    }

    private func loadPrefs() {
        let defaults = UserDefaults.standard
        if let rawMode = defaults.string(forKey: prefsPrefix + "mode"),
           let m = ReaderLayoutMode(rawValue: rawMode) {
            readMode = m
        } else {
            readMode = kind == .gallery ? .single : .strip
        }
        if let rawEnh = defaults.string(forKey: prefsPrefix + "enhance"),
           let e = ReaderEnhanceMode(rawValue: rawEnh) {
            enhanceMode = e
        } else {
            enhanceMode = kind == .gallery ? .photo : .anime
        }
        if let rawEng = defaults.string(forKey: prefsPrefix + "engine"),
           let eng = ReaderEnhanceEngine(rawValue: rawEng) {
            enhanceEngine = eng
        } else {
            enhanceEngine = .ai
        }
        if let rawStr = defaults.string(forKey: prefsPrefix + "strength"),
           let s = ReaderEnhanceStrength(rawValue: rawStr) {
            enhanceStrength = s
        } else {
            enhanceStrength = .standard
        }
        autoCrop = defaults.bool(forKey: prefsPrefix + "crop")
        warmBg = defaults.bool(forKey: prefsPrefix + "warm")
    }

    private func savePrefs() {
        let defaults = UserDefaults.standard
        defaults.set(readMode.rawValue, forKey: prefsPrefix + "mode")
        defaults.set(enhanceMode.rawValue, forKey: prefsPrefix + "enhance")
        defaults.set(enhanceEngine.rawValue, forKey: prefsPrefix + "engine")
        defaults.set(enhanceStrength.rawValue, forKey: prefsPrefix + "strength")
        defaults.set(autoCrop, forKey: prefsPrefix + "crop")
        defaults.set(warmBg, forKey: prefsPrefix + "warm")
    }
}

// MARK: - Progressive Raw-First + Animated Enhancement Reveal

private enum ReaderSourceLoader {
    @MainActor
    static func loadRaw(source: ReaderPageSource, model: AppModel) async -> UIImage? {
        switch source {
        case .url(let u):
            return await ImageCache.shared.cachedOrLoad(u, maxPixel: 4096)
        case .comicArchivePage(let aid, let pIdx, let fallbackURL):
            if let direct = await ComicDirectStore.shared.image(assetId: aid, index: pIdx, model: model) {
                return direct
            }
            return await ImageCache.shared.cachedOrLoad(fallbackURL, maxPixel: 4096)
        case .remoteAsset(let aid, let rp, let fallbackURL):
            if !aid.isEmpty, let resolved = await model.imageSource(assetId: aid, remotePath: rp)?.url {
                if let img = await ImageCache.shared.cachedOrLoad(resolved, maxPixel: 4096) {
                    return img
                }
            }
            if let direct = model.alistDirectURL(remotePath: rp),
               let img = await ImageCache.shared.cachedOrLoad(direct, maxPixel: 4096) {
                return img
            }
            return await ImageCache.shared.cachedOrLoad(fallbackURL, maxPixel: 4096)
        }
    }
}

private struct EnhanceRevealSweepOverlay: View {
    @State private var sweepProgress: CGFloat = -0.35

    var body: some View {
        GeometryReader { geo in
            LinearGradient(
                colors: [.clear, Color.cyan.opacity(0.28), Color.white.opacity(0.32), .clear],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            .frame(width: geo.size.width * 0.48, height: geo.size.height * 1.4)
            .rotationEffect(.degrees(14))
            .offset(x: sweepProgress * geo.size.width * 1.4)
            .onAppear {
                withAnimation(.easeInOut(duration: 0.65)) {
                    sweepProgress = 1.15
                }
            }
        }
        .clipped()
        .allowsHitTesting(false)
    }
}

private struct SplitCompareOverlayView: View {
    let rawImage: UIImage
    let enhancedImage: UIImage
    @Binding var splitRatio: CGFloat

    var body: some View {
        GeometryReader { geo in
            let w = max(1, geo.size.width)
            let splitX = min(max(24, w * splitRatio), max(24, w - 24))
            ZStack(alignment: .leading) {
                Image(uiImage: enhancedImage)
                    .resizable()
                    .scaledToFit()
                    .frame(width: geo.size.width, height: geo.size.height)

                Image(uiImage: rawImage)
                    .resizable()
                    .scaledToFit()
                    .frame(width: geo.size.width, height: geo.size.height)
                    .mask(
                        HStack(spacing: 0) {
                            Color.white.frame(width: splitX)
                            Spacer(minLength: 0)
                        }
                    )

                Rectangle()
                    .fill(Color.cyan.opacity(0.92))
                    .frame(width: 2)
                    .offset(x: splitX - 1)
                    .allowsHitTesting(false)

                VStack {
                    Spacer()
                    HStack(spacing: 6) {
                        Text("原图")
                            .font(.system(size: 10, weight: .bold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 3)
                            .background(Color.black.opacity(0.75), in: Capsule())
                        Image(systemName: "arrow.left.and.right")
                            .font(.system(size: 11, weight: .bold))
                            .foregroundStyle(.black)
                            .frame(width: 28, height: 28)
                            .background(Color.cyan, in: Circle())
                            .shadow(color: .black.opacity(0.4), radius: 4)
                        Text("增强")
                            .font(.system(size: 10, weight: .bold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 3)
                            .background(Color.black.opacity(0.75), in: Capsule())
                    }
                    .position(x: splitX, y: geo.size.height * 0.5)
                    Spacer()
                }
                .contentShape(Rectangle())
                .highPriorityGesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { value in
                            splitRatio = min(0.94, max(0.06, value.location.x / w))
                        }
                )
            }
        }
    }
}

private struct EnhanceControlPopoverContent: View {
    @Binding var enhanceMode: ReaderEnhanceMode
    @Binding var enhanceEngine: ReaderEnhanceEngine
    @Binding var enhanceStrength: ReaderEnhanceStrength
    @Binding var splitCompare: Bool
    let autoCrop: Bool
    @Binding var peekingOriginal: Bool
    let onPrefsChanged: () -> Void

    @EnvironmentObject private var model: AppModel
    @ObservedObject private var manager = EnhanceModelManager.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 11) {
            HStack {
                Text("AI & Metal 3 画质增强").font(.caption.bold()).foregroundStyle(.white.opacity(0.75))
                Spacer()
                if enhanceMode != .off || autoCrop {
                    Text(enhanceEngine == .ai && manager.isAnyReady ? "15PM ANE 神经超分" : "Multi-Pass GPU")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.cyan)
                }
            }

            HStack(spacing: 6) {
                ForEach(ReaderEnhanceMode.allCases) { m in
                    Button(m.label) {
                        enhanceMode = m
                        onPrefsChanged()
                    }
                    .font(.system(size: 11, weight: .semibold))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 8)
                    .background(enhanceMode == m ? Color.cyan.opacity(0.32) : Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 9))
                    .foregroundStyle(.white)
                }
            }

            if enhanceMode != .off {
                HStack(spacing: 6) {
                    Text("引擎")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.white.opacity(0.7))
                    ForEach(ReaderEnhanceEngine.allCases) { eng in
                        Button(eng.label) {
                            enhanceEngine = eng
                            onPrefsChanged()
                        }
                        .font(.caption2.weight(.semibold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 6)
                        .background(enhanceEngine == eng ? Color.cyan.opacity(0.3) : Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
                        .foregroundStyle(.white)
                    }
                }

                HStack(spacing: 6) {
                    Text("强度")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.white.opacity(0.7))
                    ForEach(ReaderEnhanceStrength.allCases) { st in
                        Button(st.label) {
                            enhanceStrength = st
                            onPrefsChanged()
                        }
                        .font(.caption2.weight(.semibold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 6)
                        .background(enhanceStrength == st ? Color.cyan.opacity(0.3) : Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
                        .foregroundStyle(.white)
                    }
                }

                modelManagementBox
            }

            if enhanceMode != .off || autoCrop {
                HStack(spacing: 8) {
                    Button {
                        splitCompare.toggle()
                    } label: {
                        Label("分屏对比", systemImage: "rectangle.split.2x1")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(splitCompare ? .black : .white)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 8)
                            .background(splitCompare ? Color.cyan : Color.white.opacity(0.10), in: RoundedRectangle(cornerRadius: 9))
                    }

                    Label(peekingOriginal ? "原图中…" : "按住对比", systemImage: "eye")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(peekingOriginal ? .black : .cyan)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 8)
                        .background(peekingOriginal ? Color.cyan : Color.cyan.opacity(0.16), in: RoundedRectangle(cornerRadius: 9))
                        .gesture(
                            DragGesture(minimumDistance: 0)
                                .onChanged { _ in peekingOriginal = true }
                                .onEnded { _ in peekingOriginal = false }
                        )
                }
            }
        }
    }

    @ViewBuilder
    private var modelManagementBox: some View {
        let busyId = EnhanceModelManager.knownIds.first { manager.state(for: $0).isBusy }
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Image(systemName: manager.allReady ? "cpu.fill" : "arrow.down.circle")
                    .foregroundStyle(manager.allReady ? .green : .cyan)
                    .font(.caption)
                VStack(alignment: .leading, spacing: 2) {
                    Text(manager.allReady ? "CoreML 超分模型已就绪 (15PM 神经引擎)" : "按需下载 AI 超分/修复模型（约 11 MB）")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.white)
                    if let bid = busyId {
                        Text(statusText(for: manager.state(for: bid), name: manager.displayName(for: bid)))
                            .font(.system(size: 10))
                            .foregroundStyle(.cyan)
                    } else if let failedMsg = EnhanceModelManager.knownIds.compactMap({ id -> String? in
                        if case .failed(let msg) = manager.state(for: id) { return msg }
                        return nil
                    }).first {
                        Text("上次失败：\(failedMsg)")
                            .font(.system(size: 10))
                            .foregroundStyle(.orange)
                            .lineLimit(1)
                    } else {
                        Text(manager.allReady ? "低清漫画 2× 超清重建 · 老漫智能去噪 · 零服务器负载" : "不占服务器 CPU，首次一键缓存到本机即可")
                            .font(.system(size: 10))
                            .foregroundStyle(.white.opacity(0.65))
                    }
                }
                Spacer()
                if busyId != nil {
                    ProgressView().controlSize(.mini).tint(.cyan)
                } else if manager.allReady {
                    Button {
                        for id in EnhanceModelManager.knownIds {
                            manager.deleteLocalModel(id)
                        }
                    } label: {
                        Image(systemName: "trash")
                            .font(.caption2)
                            .foregroundStyle(.white.opacity(0.65))
                            .padding(6)
                            .background(Color.white.opacity(0.08), in: Circle())
                    }
                } else if let client = model.apiClient {
                    Button("下载") {
                        Task { await manager.downloadAll(client: client) }
                    }
                    .font(.caption2.weight(.bold))
                    .foregroundStyle(.black)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(Color.cyan, in: Capsule())
                }
            }
            if let bid = busyId, case .downloading(let pct) = manager.state(for: bid) {
                ProgressView(value: pct, total: 1.0)
                    .tint(.cyan)
            }
        }
        .padding(9)
        .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(Color.white.opacity(0.10), lineWidth: 0.8))
    }

    private func statusText(for state: EnhanceModelInstallState, name: String) -> String {
        switch state {
        case .preparingServer: return "准备服务端静态包 (\(name))…"
        case .downloading(let ratio): return "下载 \(name)：\(Int(ratio * 100))%"
        case .compiling: return "正在本机编译 ANE 神经模型…"
        case .ready: return "\(name) 已就绪"
        case .failed(let msg): return msg
        case .notDownloaded: return "未下载"
        }
    }
}

private struct EnhancedReaderPageView: View, Equatable {
    let source: ReaderPageSource
    let enhanceMode: ReaderEnhanceMode
    var enhanceEngine: ReaderEnhanceEngine = .ai
    let enhanceStrength: ReaderEnhanceStrength
    let autoCrop: Bool
    var animateReveal: Bool = true
    var splitCompare: Bool = false
    @Binding var splitRatio: CGFloat

    init(
        source: ReaderPageSource,
        enhanceMode: ReaderEnhanceMode,
        enhanceEngine: ReaderEnhanceEngine = .ai,
        enhanceStrength: ReaderEnhanceStrength,
        autoCrop: Bool,
        animateReveal: Bool = true,
        splitCompare: Bool = false,
        splitRatio: Binding<CGFloat> = .constant(0.5)
    ) {
        self.source = source
        self.enhanceMode = enhanceMode
        self.enhanceEngine = enhanceEngine
        self.enhanceStrength = enhanceStrength
        self.autoCrop = autoCrop
        self.animateReveal = animateReveal
        self.splitCompare = splitCompare
        self._splitRatio = splitRatio
    }

    static func == (lhs: EnhancedReaderPageView, rhs: EnhancedReaderPageView) -> Bool {
        lhs.source == rhs.source &&
        lhs.enhanceMode == rhs.enhanceMode &&
        lhs.enhanceEngine == rhs.enhanceEngine &&
        lhs.enhanceStrength == rhs.enhanceStrength &&
        lhs.autoCrop == rhs.autoCrop &&
        lhs.animateReveal == rhs.animateReveal &&
        lhs.splitCompare == rhs.splitCompare
    }

    @EnvironmentObject private var model: AppModel
    @ObservedObject private var modelManager = EnhanceModelManager.shared
    @State private var rawImage: UIImage?
    @State private var displayImage: UIImage?
    @State private var showRevealAnimation = false

    private var enhanceKey: String {
        "\(source.cacheKey)|\(enhanceMode.rawValue)|\(enhanceEngine.rawValue)|\(enhanceStrength.rawValue)|\(autoCrop ? 1 : 0)|\(modelManager.allReady ? 1 : 0)"
    }

    /// 优先同步命中增强缓存，让条漫滑入首帧即直出增强图（零闪屏、零布局跳动）
    private var resolvedImage: UIImage? {
        if enhanceMode != .off || autoCrop {
            if let hit = MetalImageEnhancer.shared.cachedResult(
                cacheKey: source.cacheKey,
                mode: enhanceMode,
                engine: enhanceEngine,
                strength: enhanceStrength,
                autoCrop: autoCrop
            ) {
                return hit
            }
            return displayImage ?? rawImage
        }
        return rawImage ?? displayImage
    }

    var body: some View {
        ZStack {
            if splitCompare, let raw = rawImage, let enh = resolvedImage {
                SplitCompareOverlayView(rawImage: raw, enhancedImage: enh, splitRatio: $splitRatio)
                    .aspectRatio(raw.size.width / max(1, raw.size.height), contentMode: .fit)
                    .frame(maxWidth: .infinity)
            } else if let img = resolvedImage {
                if animateReveal {
                    Image(uiImage: img)
                        .resizable()
                        .scaledToFit()
                        .frame(maxWidth: .infinity)
                        .transition(.opacity)
                } else {
                    Image(uiImage: img)
                        .resizable()
                        .scaledToFit()
                        .frame(maxWidth: .infinity)
                }
            } else {
                ProgressView()
                    .tint(.white.opacity(0.6))
                    .frame(maxWidth: .infinity, minHeight: 360)
            }

            if animateReveal && showRevealAnimation {
                EnhanceRevealSweepOverlay()
                VStack {
                    HStack {
                        Spacer()
                        Label("已增强", systemImage: "sparkles")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 4)
                            .background(Color.black.opacity(0.68), in: Capsule())
                            .overlay(Capsule().stroke(Color.cyan.opacity(0.55), lineWidth: 1))
                            .padding(10)
                    }
                    Spacer()
                }
                .transition(.opacity)
                .allowsHitTesting(false)
            }
        }
        .task(id: enhanceKey) {
            await loadAndEnhance()
        }
    }

    private func loadAndEnhance() async {
        let needEnhance = (enhanceMode != .off || autoCrop)
        if needEnhance,
           let hit = MetalImageEnhancer.shared.cachedResult(
               cacheKey: source.cacheKey,
               mode: enhanceMode,
               engine: enhanceEngine,
               strength: enhanceStrength,
               autoCrop: autoCrop
           ) {
            displayImage = hit
            showRevealAnimation = false
            return
        }

        let base: UIImage
        if let existing = rawImage {
            base = existing
        } else if let loaded = await ReaderSourceLoader.loadRaw(source: source, model: model) {
            guard !Task.isCancelled else { return }
            rawImage = loaded
            base = loaded
        } else {
            return
        }

        if !needEnhance {
            displayImage = base
            showRevealAnimation = false
            return
        }

        if let hit = MetalImageEnhancer.shared.cachedResult(
            cacheKey: source.cacheKey,
            mode: enhanceMode,
            engine: enhanceEngine,
            strength: enhanceStrength,
            autoCrop: autoCrop
        ) {
            displayImage = hit
            return
        }

        if animateReveal {
            try? await Task.sleep(for: .milliseconds(60))
            guard !Task.isCancelled else { return }
        }

        guard let processed = await MetalImageEnhancer.shared.processAsync(
            image: base,
            cacheKey: source.cacheKey,
            mode: enhanceMode,
            engine: enhanceEngine,
            strength: enhanceStrength,
            autoCrop: autoCrop,
            highPriority: true
        ), !Task.isCancelled else { return }

        if animateReveal {
            withAnimation(.easeInOut(duration: 0.28)) {
                displayImage = processed
                showRevealAnimation = true
            }
            try? await Task.sleep(for: .milliseconds(1000))
            if !Task.isCancelled {
                withAnimation(.easeOut(duration: 0.25)) {
                    showRevealAnimation = false
                }
            }
        } else {
            // 条漫滚动模式静默无动画替换，绝不触发 LazyVStack 隐式布局动画卡顿
            displayImage = processed
        }
    }
}

private struct ZoomableReaderPageRepresentable: UIViewRepresentable {
    let image: UIImage
    let warmBg: Bool
    let canLongPress: Bool
    let onSingleTap: () -> Void
    let onLongPressChanged: (Bool) -> Void
    let onZoomScaleChanged: (CGFloat) -> Void

    func makeUIView(context: Context) -> ZoomScrollView {
        let view = ZoomScrollView()
        view.backgroundColor = warmBg ? UIColor(red: 0.96, green: 0.95, blue: 0.92, alpha: 1.0) : .black
        view.canLongPress = canLongPress
        view.onSingleTap = onSingleTap
        view.onLongPressChanged = onLongPressChanged
        view.onZoomScaleChanged = onZoomScaleChanged
        view.updateImage(image, preserveZoom: false, animated: false)
        return view
    }

    func updateUIView(_ view: ZoomScrollView, context: Context) {
        view.backgroundColor = warmBg ? UIColor(red: 0.96, green: 0.95, blue: 0.92, alpha: 1.0) : .black
        view.canLongPress = canLongPress
        view.onSingleTap = onSingleTap
        view.onLongPressChanged = onLongPressChanged
        view.onZoomScaleChanged = onZoomScaleChanged
        view.updateImage(image, preserveZoom: true, animated: true)
    }
}

private struct ZoomableReaderPageView: View {
    let source: ReaderPageSource
    let enhanceMode: ReaderEnhanceMode
    var enhanceEngine: ReaderEnhanceEngine = .ai
    let enhanceStrength: ReaderEnhanceStrength
    let autoCrop: Bool
    let warmBg: Bool
    let canLongPress: Bool
    var splitCompare: Bool = false
    @Binding var splitRatio: CGFloat
    let onSingleTap: () -> Void
    let onLongPressChanged: (Bool) -> Void
    let onZoomScaleChanged: (CGFloat) -> Void

    @EnvironmentObject private var model: AppModel
    @ObservedObject private var modelManager = EnhanceModelManager.shared
    @State private var rawImage: UIImage?
    @State private var displayImage: UIImage?
    @State private var showRevealAnimation = false

    private var enhanceKey: String {
        "\(source.cacheKey)|\(enhanceMode.rawValue)|\(enhanceEngine.rawValue)|\(enhanceStrength.rawValue)|\(autoCrop ? 1 : 0)|\(modelManager.allReady ? 1 : 0)"
    }

    var body: some View {
        ZStack {
            if splitCompare, let raw = rawImage, let enh = displayImage {
                SplitCompareOverlayView(rawImage: raw, enhancedImage: enh, splitRatio: $splitRatio)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .contentShape(Rectangle())
                    .onTapGesture { onSingleTap() }
            } else if let img = displayImage ?? rawImage {
                ZoomableReaderPageRepresentable(
                    image: img,
                    warmBg: warmBg,
                    canLongPress: canLongPress,
                    onSingleTap: onSingleTap,
                    onLongPressChanged: onLongPressChanged,
                    onZoomScaleChanged: onZoomScaleChanged
                )
            } else {
                ProgressView()
                    .tint(.white.opacity(0.6))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .contentShape(Rectangle())
                    .onTapGesture { onSingleTap() }
            }

            if showRevealAnimation {
                EnhanceRevealSweepOverlay()
                VStack {
                    HStack {
                        Spacer()
                        Label("已增强", systemImage: "sparkles")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 4)
                            .background(Color.black.opacity(0.68), in: Capsule())
                            .overlay(Capsule().stroke(Color.cyan.opacity(0.55), lineWidth: 1))
                            .padding(.top, 56)
                            .padding(.trailing, 14)
                    }
                    Spacer()
                }
                .transition(.opacity)
                .allowsHitTesting(false)
            }
        }
        .task(id: source.id) {
            if let ui = await ReaderSourceLoader.loadRaw(source: source, model: model) {
                rawImage = ui
                await applyEnhancement(ui)
            }
        }
        .task(id: enhanceKey) {
            if let ui = rawImage {
                await applyEnhancement(ui)
            }
        }
    }

    private func applyEnhancement(_ base: UIImage) async {
        if enhanceMode == .off && !autoCrop {
            displayImage = base
            showRevealAnimation = false
            return
        }
        if let hit = MetalImageEnhancer.shared.cachedResult(
            cacheKey: source.cacheKey,
            mode: enhanceMode,
            engine: enhanceEngine,
            strength: enhanceStrength,
            autoCrop: autoCrop
        ) {
            displayImage = hit
            return
        }
        try? await Task.sleep(for: .milliseconds(60))
        guard !Task.isCancelled else { return }
        guard let processed = await MetalImageEnhancer.shared.processAsync(
            image: base,
            cacheKey: source.cacheKey,
            mode: enhanceMode,
            engine: enhanceEngine,
            strength: enhanceStrength,
            autoCrop: autoCrop,
            highPriority: true
        ), !Task.isCancelled else { return }
        withAnimation(.easeInOut(duration: 0.30)) {
            displayImage = processed
            showRevealAnimation = true
        }
        try? await Task.sleep(for: .milliseconds(1100))
        if !Task.isCancelled {
            withAnimation(.easeOut(duration: 0.3)) {
                showRevealAnimation = false
            }
        }
    }
}

// MARK: - Archive Entry Wrapper (Local Comics & Archive Galleries)

struct ComicReaderView: View {
    let target: ComicArchiveTarget
    var kind: ReaderKind = .comic
    var chapters: [ComicReaderChapterItem] = []
    var onSelectChapter: ((String) -> Void)? = nil

    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss

    @State private var pageSources: [ReaderPageSource] = []
    @State private var loading = true
    @State private var errorText = ""

    var body: some View {
        Group {
            if loading {
                ZStack {
                    Color.black.ignoresSafeArea()
                    ProgressView("解析页面中…")
                        .tint(.white)
                        .foregroundStyle(.white)
                }
            } else if !errorText.isEmpty {
                NavigationStack {
                    ContentUnavailableView("无法打开", systemImage: "exclamationmark.triangle", description: Text(errorText))
                        .toolbar {
                            ToolbarItem(placement: .topBarTrailing) { Button("关闭") { dismiss() } }
                        }
                }
            } else {
                ComicGalleryReaderView(
                    kind: kind,
                    title: target.title,
                    sources: pageSources,
                    chapters: chapters,
                    onSelectChapter: onSelectChapter
                )
            }
        }
        .task(id: target.id) { await load() }
    }

    private func load() async {
        guard let client = model.apiClient else {
            errorText = "未连接服务端"
            loading = false
            return
        }
        loading = true
        errorText = ""
        pageSources = []
        if let manifest = try? await client.comicArchiveManifest(assetId: target.id), !manifest.pages.isEmpty {
            ComicDirectStore.shared.remember(assetId: target.id, manifest)
            pageSources = manifest.pages.compactMap { page in
                guard let fallback = client.comicPageURL(assetId: target.id, pageIndex: page.index, thumb: false) else {
                    return nil
                }
                return .comicArchivePage(assetId: target.id, pageIndex: page.index, fallbackURL: fallback)
            }
            if !pageSources.isEmpty {
                loading = false
                return
            }
        }
        do {
            let info = try await client.inspectComicArchive(assetId: target.id)
            pageSources = info.pages.compactMap { page in
                guard let url = client.comicPageURL(assetId: target.id, pageIndex: page.index, thumb: false) else {
                    return nil
                }
                return .url(url)
            }
            if pageSources.isEmpty { errorText = "压缩包内没有可阅读图片" }
        } catch {
            errorText = error.localizedDescription
        }
        loading = false
    }
}
