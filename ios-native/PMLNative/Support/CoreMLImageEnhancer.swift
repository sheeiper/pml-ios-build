import Accelerate
import CoreML
import Foundation
import UIKit

extension Notification.Name {
    static let enhanceModelsDidChange = Notification.Name("pml.enhanceModelsDidChange")
}

enum EnhanceModelInstallState: Equatable {
    case notDownloaded
    case preparingServer
    case downloading(Double)
    case compiling
    case ready
    case failed(String)

    var isBusy: Bool {
        switch self {
        case .preparingServer, .downloading, .compiling:
            return true
        default:
            return false
        }
    }
}

/// 按需管理服务端静态托管的 CoreML 超分与去噪模型（客户端 ANE 推理，服务端零算力开销）。
@MainActor
final class EnhanceModelManager: ObservableObject {
    static let shared = EnhanceModelManager()

    static let mangaRestoreId = "manga_restore"
    static let photoSrId = "photo_sr"
    static let knownIds = [mangaRestoreId, photoSrId]

    @Published private(set) var manifest: [EnhanceModelManifestItem] = []
    @Published private(set) var states: [String: EnhanceModelInstallState] = [:]

    private let compileLock = NSLock()
    private nonisolated(unsafe) var compiledModels: [String: MLModel] = [:]

    private init() {
        syncDiskStates()
    }

    private static var modelsRootDir: URL {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        let dir = appSupport.appendingPathComponent("EnhanceModels", isDirectory: true)
        if !FileManager.default.fileExists(atPath: dir.path) {
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            var mutableDir = dir
            try? mutableDir.setResourceValues(values)
        }
        return dir
    }

    private static func compiledModelDir(for id: String) -> URL {
        modelsRootDir.appendingPathComponent("\(id).mlmodelc", isDirectory: true)
    }

    private static func isCompiledOnDisk(_ id: String) -> Bool {
        let url = compiledModelDir(for: id)
        var isDir: ObjCBool = false
        return FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir) && isDir.boolValue
    }

    func syncDiskStates() {
        for id in Self.knownIds {
            if case .some(let cur) = states[id], cur.isBusy { continue }
            states[id] = Self.isCompiledOnDisk(id) ? .ready : .notDownloaded
        }
    }

    func refreshStatus(client: PMLAPIClient?) async {
        syncDiskStates()
        guard let client else { return }
        if let list = try? await client.listEnhanceModels() {
            manifest = list
        }
    }

    func isReady(_ id: String) -> Bool {
        Self.isCompiledOnDisk(id)
    }

    var isAnyReady: Bool {
        Self.knownIds.contains { Self.isCompiledOnDisk($0) }
    }

    var allReady: Bool {
        Self.knownIds.allSatisfy { Self.isCompiledOnDisk($0) }
    }

    func state(for id: String) -> EnhanceModelInstallState {
        if Self.isCompiledOnDisk(id) { return .ready }
        return states[id] ?? .notDownloaded
    }

    func displayName(for id: String) -> String {
        if let hit = manifest.first(where: { $0.id == id }) {
            return hit.name
        }
        return id == Self.mangaRestoreId ? "漫画去噪修复" : "高清 2× 超分去噪"
    }

    func downloadAll(client: PMLAPIClient) async {
        for id in Self.knownIds where !Self.isCompiledOnDisk(id) {
            await downloadAndCompile(modelId: id, client: client)
        }
    }

    func downloadAndCompile(modelId: String, client: PMLAPIClient) async {
        if Self.isCompiledOnDisk(modelId) {
            states[modelId] = .ready
            return
        }
        if let cur = states[modelId], cur.isBusy { return }

        let tmpPackageDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("pml-mlpkg-\(modelId)-\(UUID().uuidString).mlpackage", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tmpPackageDir) }

        do {
            // 1. 查询清单，若服务端尚未就绪则先由服务端拉取静态包
            var item = manifest.first(where: { $0.id == modelId })
            if item == nil {
                manifest = (try? await client.listEnhanceModels()) ?? manifest
                item = manifest.first(where: { $0.id == modelId })
            }
            if item == nil || item?.ready != true {
                states[modelId] = .preparingServer
                let prepared = try await client.ensureServerEnhanceModel(id: modelId)
                item = prepared
                if let idx = manifest.firstIndex(where: { $0.id == modelId }) {
                    manifest[idx] = prepared
                } else {
                    manifest.append(prepared)
                }
            }
            guard let targetItem = item, targetItem.ready, !targetItem.files.isEmpty else {
                states[modelId] = .failed("服务端模型未就绪")
                return
            }

            // 2. 分文件下载并报告整体字节进度
            let totalBytes = max(UInt64(1), targetItem.files.reduce(0) { $0 + $1.sizeBytes })
            var downloadedBytes: UInt64 = 0
            states[modelId] = .downloading(0)

            for file in targetItem.files {
                guard let fileURL = client.enhanceModelFileURL(relativePath: file.url) else {
                    throw PMLAPIClient.APIError.badURL
                }
                var req = URLRequest(url: fileURL, timeoutInterval: 180)
                req.httpMethod = "GET"
                for (k, v) in client.basicAuthHeaders { req.setValue(v, forHTTPHeaderField: k) }

                let destURL = tmpPackageDir.appendingPathComponent(file.relPath)
                try FileManager.default.createDirectory(
                    at: destURL.deletingLastPathComponent(),
                    withIntermediateDirectories: true
                )

                let (asyncBytes, resp) = try await URLSession.shared.bytes(for: req)
                guard let http = resp as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
                    throw PMLAPIClient.APIError.server("下载模型文件失败（\(file.relPath)）")
                }

                FileManager.default.createFile(atPath: destURL.path, contents: nil)
                let handle = try FileHandle(forWritingTo: destURL)
                defer { try? handle.close() }

                var chunk = Data()
                chunk.reserveCapacity(65536)
                var lastReportedRatio = Double(downloadedBytes) / Double(totalBytes)
                for try await byte in asyncBytes {
                    chunk.append(byte)
                    if chunk.count >= 65536 {
                        try handle.write(contentsOf: chunk)
                        downloadedBytes += UInt64(chunk.count)
                        chunk.removeAll(keepingCapacity: true)
                        let ratio = min(0.99, Double(downloadedBytes) / Double(totalBytes))
                        if ratio - lastReportedRatio >= 0.02 {
                            lastReportedRatio = ratio
                            states[modelId] = .downloading(ratio)
                        }
                    }
                }
                if !chunk.isEmpty {
                    try handle.write(contentsOf: chunk)
                    downloadedBytes += UInt64(chunk.count)
                }
                states[modelId] = .downloading(min(0.99, Double(downloadedBytes) / Double(totalBytes)))
            }

            // 3. 本地编译为 ANE 优化的 .mlmodelc 目录
            states[modelId] = .compiling
            let compiledTemp = try await Task.detached(priority: .userInitiated) {
                try MLModel.compileModel(at: tmpPackageDir)
            }.value

            let finalDir = Self.compiledModelDir(for: modelId)
            if FileManager.default.fileExists(atPath: finalDir.path) {
                try? FileManager.default.removeItem(at: finalDir)
            }
            try FileManager.default.moveItem(at: compiledTemp, to: finalDir)

            compileLock.lock()
            compiledModels.removeValue(forKey: modelId)
            compileLock.unlock()

            states[modelId] = .ready
            NotificationCenter.default.post(name: .enhanceModelsDidChange, object: modelId)
        } catch {
            states[modelId] = .failed(error.localizedDescription)
        }
    }

    func deleteLocalModel(_ id: String) {
        compileLock.lock()
        compiledModels.removeValue(forKey: id)
        compileLock.unlock()
        try? FileManager.default.removeItem(at: Self.compiledModelDir(for: id))
        states[id] = .notDownloaded
        NotificationCenter.default.post(name: .enhanceModelsDidChange, object: id)
    }

    /// 供后台推理线程调用：按 `.all`（含 iPhone 15 Pro Max ANE 神经引擎）加载已编译模型。
    nonisolated func loadedModel(id: String) -> MLModel? {
        compileLock.lock()
        if let cached = compiledModels[id] {
            compileLock.unlock()
            return cached
        }
        compileLock.unlock()

        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        let modelURL = appSupport
            .appendingPathComponent("EnhanceModels", isDirectory: true)
            .appendingPathComponent("\(id).mlmodelc", isDirectory: true)
        guard FileManager.default.fileExists(atPath: modelURL.path) else { return nil }

        let cfg = MLModelConfiguration()
        cfg.computeUnits = .all
        guard let loaded = try? MLModel(contentsOf: modelURL, configuration: cfg) else { return nil }

        compileLock.lock()
        compiledModels[id] = loaded
        compileLock.unlock()
        return loaded
    }
}

/// CoreML ANE 分块超分与去噪引擎（512/256 分块 + 重叠羽化拼接 + 高清原图分辨率保护）。
final class CoreMLSuperResEngine {
    static let shared = CoreMLSuperResEngine()
    private init() {}

    func enhance(
        image: UIImage,
        modeKey: String,
        strengthFactor: Float
    ) -> UIImage? {
        guard let cg = image.cgImage else { return nil }
        let srcW = cg.width
        let srcH = cg.height
        let maxSrc = max(srcW, srcH)
        guard srcW >= 32, srcH >= 32 else { return nil }

        let chosen: (modelId: String, targetScale: Double)? = {
            switch modeKey {
            case "manga":
                if EnhanceModelManager.shared.loadedModel(id: EnhanceModelManager.mangaRestoreId) != nil {
                    let s = maxSrc > 3600 ? 3600.0 / Double(maxSrc) : 1.0
                    return (EnhanceModelManager.mangaRestoreId, s)
                }
                return nil
            case "anime":
                if maxSrc < 1800,
                   EnhanceModelManager.shared.loadedModel(id: EnhanceModelManager.photoSrId) != nil {
                    let s = min(2.0, 3600.0 / Double(maxSrc))
                    return (EnhanceModelManager.photoSrId, s)
                }
                if EnhanceModelManager.shared.loadedModel(id: EnhanceModelManager.mangaRestoreId) != nil {
                    let s = maxSrc > 3600 ? 3600.0 / Double(maxSrc) : 1.0
                    return (EnhanceModelManager.mangaRestoreId, s)
                }
                return nil
            case "photo":
                // 本身已是高清大图的写真不再做分块超分，交由 Metal 无损色度降噪+亮度质感处理
                if maxSrc < 2000,
                   EnhanceModelManager.shared.loadedModel(id: EnhanceModelManager.photoSrId) != nil {
                    let s = min(2.0, 3600.0 / Double(maxSrc))
                    return (EnhanceModelManager.photoSrId, s)
                }
                return nil
            default:
                return nil
            }
        }()

        guard let job = chosen,
              let mlModel = EnhanceModelManager.shared.loadedModel(id: job.modelId) else {
            return nil
        }

        // 将用户强度因子映射到自然融合权重（避免低清图 AI 重建过度塑料或轻度挡效果不明显）
        let blend: Float = min(1.0, max(0.55, 0.55 + (strengthFactor - 0.65) * 0.56))
        return runTiled(cgImage: cg, model: mlModel, targetScale: job.targetScale, blend: blend)
    }

    private func runTiled(
        cgImage: CGImage,
        model: MLModel,
        targetScale: Double,
        blend: Float
    ) -> UIImage? {
        let desc = model.modelDescription
        guard let inEntry = desc.inputDescriptionsByName.first,
              let inConstraint = inEntry.value.multiArrayConstraint,
              let outEntry = desc.outputDescriptionsByName.first,
              let outConstraint = outEntry.value.multiArrayConstraint else {
            return nil
        }

        let inName = inEntry.key
        let outName = outEntry.key
        let inShape = inConstraint.shape.map(\.intValue)
        let outShape = outConstraint.shape.map(\.intValue)
        guard inShape.count >= 4, outShape.count >= 4 else { return nil }

        let tileIn = max(64, inShape[inShape.count - 1])
        let tileOut = max(64, outShape[outShape.count - 1])
        let srcW = cgImage.width
        let srcH = cgImage.height

        // 1. 将输入 CGImage 转为线性 RGBA Float32 缓冲
        var srcRGBA = [UInt8](repeating: 0, count: srcW * srcH * 4)
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        guard let inCtx = CGContext(
            data: &srcRGBA,
            width: srcW,
            height: srcH,
            bitsPerComponent: 8,
            bytesPerRow: srcW * 4,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }
        inCtx.draw(cgImage, in: CGRect(x: 0, y: 0, width: srcW, height: srcH))

        var srcF32 = [Float](repeating: 0, count: srcW * srcH * 3)
        let inv255: Float = 1.0 / 255.0
        for i in 0..<(srcW * srcH) {
            let p = i * 4
            let d = i * 3
            srcF32[d] = Float(srcRGBA[p]) * inv255
            srcF32[d + 1] = Float(srcRGBA[p + 1]) * inv255
            srcF32[d + 2] = Float(srcRGBA[p + 2]) * inv255
        }
        srcRGBA.removeAll(keepingCapacity: false)

        let outW = max(1, Int((Double(srcW) * targetScale).rounded()))
        let outH = max(1, Int((Double(srcH) * targetScale).rounded()))
        let scaleX = Double(outW) / Double(srcW)
        let scaleY = Double(outH) / Double(srcH)

        var accumRGB = [Float](repeating: 0, count: outW * outH * 3)
        var accumW = [Float](repeating: 0, count: outW * outH)

        let overlap = min(16, tileIn / 8)
        let step = max(tileIn / 2, tileIn - overlap * 2)
        let xStarts = Self.tileCoordinates(total: srcW, tile: tileIn, step: step)
        let yStarts = Self.tileCoordinates(total: srcH, tile: tileIn, step: step)

        guard let inArray = try? MLMultiArray(shape: inConstraint.shape, dataType: inConstraint.dataType) else {
            return nil
        }
        let inCStride = inArray.strides[inArray.strides.count - 3].intValue
        let inYStride = inArray.strides[inArray.strides.count - 2].intValue
        let inXStride = inArray.strides[inArray.strides.count - 1].intValue

        // 单个分块的三通道临时 Float32 平面缓冲
        var planeR = [Float](repeating: 0, count: tileIn * tileIn)
        var planeG = [Float](repeating: 0, count: tileIn * tileIn)
        var planeB = [Float](repeating: 0, count: tileIn * tileIn)

        var outTileR = [Float](repeating: 0, count: tileOut * tileOut)
        var outTileG = [Float](repeating: 0, count: tileOut * tileOut)
        var outTileB = [Float](repeating: 0, count: tileOut * tileOut)

        let dstTileW = max(1, Int((Double(tileIn) * scaleX).rounded()))
        let dstTileH = max(1, Int((Double(tileIn) * scaleY).rounded()))
        let outOverlapX = max(1, Int((Double(overlap) * scaleX).rounded()))
        let outOverlapY = max(1, Int((Double(overlap) * scaleY).rounded()))

        for ty in yStarts {
            for tx in xStarts {
                // 填充输入分块（边界镜像/clamp 到边缘，消除黑边伪影）
                for py in 0..<tileIn {
                    let sy = min(srcH - 1, max(0, ty + py))
                    let rowBase = sy * srcW
                    let dstRowBase = py * tileIn
                    for px in 0..<tileIn {
                        let sx = min(srcW - 1, max(0, tx + px))
                        let idx = (rowBase + sx) * 3
                        let di = dstRowBase + px
                        planeR[di] = srcF32[idx]
                        planeG[di] = srcF32[idx + 1]
                        planeB[di] = srcF32[idx + 2]
                    }
                }

                Self.writePlanesToMLMultiArray(
                    inArray,
                    cStride: inCStride,
                    yStride: inYStride,
                    xStride: inXStride,
                    tileSize: tileIn,
                    r: &planeR,
                    g: &planeG,
                    b: &planeB
                )

                guard let provider = try? MLDictionaryFeatureProvider(dictionary: [inName: inArray]),
                      let pred = try? model.prediction(from: provider),
                      let outArray = pred.featureValue(for: outName)?.multiArrayValue else {
                    return nil
                }

                Self.readPlanesFromMLMultiArray(
                    outArray,
                    tileSize: tileOut,
                    r: &outTileR,
                    g: &outTileG,
                    b: &outTileB
                )

                let ox0 = Int((Double(tx) * scaleX).rounded())
                let oy0 = Int((Double(ty) * scaleY).rounded())
                let validW = min(dstTileW, outW - ox0)
                let validH = min(dstTileH, outH - oy0)
                let hasLeft = tx > 0
                let hasTop = ty > 0
                let hasRight = tx + tileIn < srcW
                let hasBottom = ty + tileIn < srcH

                for oy in 0..<validH {
                    let wy: Float = {
                        var w: Float = 1.0
                        if hasTop && oy < outOverlapY {
                            w = min(w, Float(oy + 1) / Float(outOverlapY + 1))
                        }
                        if hasBottom && oy >= validH - outOverlapY {
                            w = min(w, Float(validH - oy) / Float(outOverlapY + 1))
                        }
                        return w
                    }()

                    let sy = Float(oy) / Float(max(1, dstTileH - 1)) * Float(max(1, tileOut - 1))
                    let y0 = Int(sy)
                    let y1 = min(tileOut - 1, y0 + 1)
                    let fy = sy - Float(y0)
                    let gy = oy0 + oy

                    for ox in 0..<validW {
                        let wx: Float = {
                            var w: Float = 1.0
                            if hasLeft && ox < outOverlapX {
                                w = min(w, Float(ox + 1) / Float(outOverlapX + 1))
                            }
                            if hasRight && ox >= validW - outOverlapX {
                                w = min(w, Float(validW - ox) / Float(outOverlapX + 1))
                            }
                            return w
                        }()
                        let weight = wx * wy

                        let sx = Float(ox) / Float(max(1, dstTileW - 1)) * Float(max(1, tileOut - 1))
                        let x0 = Int(sx)
                        let x1 = min(tileOut - 1, x0 + 1)
                        let fx = sx - Float(x0)

                        let i00 = y0 * tileOut + x0
                        let i10 = y0 * tileOut + x1
                        let i01 = y1 * tileOut + x0
                        let i11 = y1 * tileOut + x1

                        let rVal = Self.bilerp(outTileR[i00], outTileR[i10], outTileR[i01], outTileR[i11], fx, fy)
                        let gVal = Self.bilerp(outTileG[i00], outTileG[i10], outTileG[i01], outTileG[i11], fx, fy)
                        let bVal = Self.bilerp(outTileB[i00], outTileB[i10], outTileB[i01], outTileB[i11], fx, fy)

                        let gx = ox0 + ox
                        let outIdx = gy * outW + gx
                        let outOff = outIdx * 3
                        accumRGB[outOff] += rVal * weight
                        accumRGB[outOff + 1] += gVal * weight
                        accumRGB[outOff + 2] += bVal * weight
                        accumW[outIdx] += weight
                    }
                }
            }
        }

        // 2. 归一化叠加权重并与原图自然融合，生成最终 CGImage
        var outBytes = [UInt8](repeating: 255, count: outW * outH * 4)
        for gy in 0..<outH {
            let sy = Float(gy) / Float(max(1, outH - 1)) * Float(max(1, srcH - 1))
            let y0 = Int(sy)
            let y1 = min(srcH - 1, y0 + 1)
            let fy = sy - Float(y0)
            for gx in 0..<outW {
                let idx = gy * outW + gx
                let w = max(1e-5, accumW[idx])
                let aiR = min(1, max(0, accumRGB[idx * 3] / w))
                let aiG = min(1, max(0, accumRGB[idx * 3 + 1] / w))
                let aiB = min(1, max(0, accumRGB[idx * 3 + 2] / w))

                let finalR: Float
                let finalG: Float
                let finalB: Float
                if blend < 0.999 {
                    let sx = Float(gx) / Float(max(1, outW - 1)) * Float(max(1, srcW - 1))
                    let x0 = Int(sx)
                    let x1 = min(srcW - 1, x0 + 1)
                    let fx = sx - Float(x0)
                    let p00 = (y0 * srcW + x0) * 3
                    let p10 = (y0 * srcW + x1) * 3
                    let p01 = (y1 * srcW + x0) * 3
                    let p11 = (y1 * srcW + x1) * 3
                    let oR = Self.bilerp(srcF32[p00], srcF32[p10], srcF32[p01], srcF32[p11], fx, fy)
                    let oG = Self.bilerp(srcF32[p00 + 1], srcF32[p10 + 1], srcF32[p01 + 1], srcF32[p11 + 1], fx, fy)
                    let oB = Self.bilerp(srcF32[p00 + 2], srcF32[p10 + 2], srcF32[p01 + 2], srcF32[p11 + 2], fx, fy)
                    finalR = oR + (aiR - oR) * blend
                    finalG = oG + (aiG - oG) * blend
                    finalB = oB + (aiB - oB) * blend
                } else {
                    finalR = aiR
                    finalG = aiG
                    finalB = aiB
                }

                let dst = idx * 4
                outBytes[dst] = UInt8(min(255, max(0, Int((finalR * 255.0).rounded()))))
                outBytes[dst + 1] = UInt8(min(255, max(0, Int((finalG * 255.0).rounded()))))
                outBytes[dst + 2] = UInt8(min(255, max(0, Int((finalB * 255.0).rounded()))))
                outBytes[dst + 3] = 255
            }
        }

        let cfData = Data(outBytes) as CFData
        guard let provider = CGDataProvider(data: cfData),
              let outCG = CGImage(
                  width: outW,
                  height: outH,
                  bitsPerComponent: 8,
                  bitsPerPixel: 32,
                  bytesPerRow: outW * 4,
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

    private static func tileCoordinates(total: Int, tile: Int, step: Int) -> [Int] {
        if total <= tile { return [0] }
        var coords: [Int] = []
        var cur = 0
        while cur + tile < total {
            coords.append(cur)
            cur += step
        }
        let last = max(0, total - tile)
        if coords.last != last { coords.append(last) }
        return coords
    }

    @inline(__always)
    private static func bilerp(_ v00: Float, _ v10: Float, _ v01: Float, _ v11: Float, _ fx: Float, _ fy: Float) -> Float {
        let top = v00 + (v10 - v00) * fx
        let bot = v01 + (v11 - v01) * fx
        return top + (bot - top) * fy
    }

    private static func writePlanesToMLMultiArray(
        _ array: MLMultiArray,
        cStride: Int,
        yStride: Int,
        xStride: Int,
        tileSize: Int,
        r: inout [Float],
        g: inout [Float],
        b: inout [Float]
    ) {
        let isF16 = (array.dataType == .float16)
        let ptr = array.dataPointer
        let channels = [r, g, b]

        for c in 0..<3 {
            let cBase = c * cStride
            channels[c].withUnsafeBufferPointer { srcBuf in
                guard let srcBase = srcBuf.baseAddress else { return }
                for y in 0..<tileSize {
                    let rowSrc = UnsafeMutablePointer(mutating: srcBase.advanced(by: y * tileSize))
                    let rowElem = cBase + y * yStride
                    if isF16 {
                        let dst16 = ptr.assumingMemoryBound(to: UInt16.self).advanced(by: rowElem)
                        if xStride == 1 {
                            var sBuf = vImage_Buffer(data: rowSrc, height: 1, width: vImagePixelCount(tileSize), rowBytes: tileSize * 4)
                            var dBuf = vImage_Buffer(data: dst16, height: 1, width: vImagePixelCount(tileSize), rowBytes: tileSize * 2)
                            vImageConvert_PlanarFtoPlanar16F(&sBuf, &dBuf, vImage_Flags(kvImageNoFlags))
                        } else {
                            var tmp16 = [UInt16](repeating: 0, count: tileSize)
                            tmp16.withUnsafeMutableBufferPointer { tb in
                                var sBuf = vImage_Buffer(data: rowSrc, height: 1, width: vImagePixelCount(tileSize), rowBytes: tileSize * 4)
                                var dBuf = vImage_Buffer(data: tb.baseAddress, height: 1, width: vImagePixelCount(tileSize), rowBytes: tileSize * 2)
                                vImageConvert_PlanarFtoPlanar16F(&sBuf, &dBuf, vImage_Flags(kvImageNoFlags))
                                for x in 0..<tileSize { dst16[x * xStride] = tb[x] }
                            }
                        }
                    } else {
                        let dst32 = ptr.assumingMemoryBound(to: Float.self).advanced(by: rowElem)
                        if xStride == 1 {
                            dst32.update(from: rowSrc, count: tileSize)
                        } else {
                            for x in 0..<tileSize { dst32[x * xStride] = rowSrc[x] }
                        }
                    }
                }
            }
        }
    }

    private static func readPlanesFromMLMultiArray(
        _ array: MLMultiArray,
        tileSize: Int,
        r: inout [Float],
        g: inout [Float],
        b: inout [Float]
    ) {
        let isF16 = (array.dataType == .float16)
        let cStride = array.strides[array.strides.count - 3].intValue
        let yStride = array.strides[array.strides.count - 2].intValue
        let xStride = array.strides[array.strides.count - 1].intValue
        let ptr = array.dataPointer

        func readChannel(_ c: Int, into dest: inout [Float]) {
            let cBase = c * cStride
            dest.withUnsafeMutableBufferPointer { dstBuf in
                guard let dstBase = dstBuf.baseAddress else { return }
                for y in 0..<tileSize {
                    let rowDst = dstBase.advanced(by: y * tileSize)
                    let rowElem = cBase + y * yStride
                    if isF16 {
                        let src16 = ptr.assumingMemoryBound(to: UInt16.self).advanced(by: rowElem)
                        if xStride == 1 {
                            var sBuf = vImage_Buffer(data: UnsafeMutablePointer(mutating: src16), height: 1, width: vImagePixelCount(tileSize), rowBytes: tileSize * 2)
                            var dBuf = vImage_Buffer(data: rowDst, height: 1, width: vImagePixelCount(tileSize), rowBytes: tileSize * 4)
                            vImageConvert_Planar16FtoPlanarF(&sBuf, &dBuf, vImage_Flags(kvImageNoFlags))
                        } else {
                            var tmp16 = [UInt16](repeating: 0, count: tileSize)
                            for x in 0..<tileSize { tmp16[x] = src16[x * xStride] }
                            tmp16.withUnsafeMutableBufferPointer { tb in
                                var sBuf = vImage_Buffer(data: tb.baseAddress, height: 1, width: vImagePixelCount(tileSize), rowBytes: tileSize * 2)
                                var dBuf = vImage_Buffer(data: rowDst, height: 1, width: vImagePixelCount(tileSize), rowBytes: tileSize * 4)
                                vImageConvert_Planar16FtoPlanarF(&sBuf, &dBuf, vImage_Flags(kvImageNoFlags))
                            }
                        }
                    } else {
                        let src32 = ptr.assumingMemoryBound(to: Float.self).advanced(by: rowElem)
                        if xStride == 1 {
                            rowDst.update(from: src32, count: tileSize)
                        } else {
                            for x in 0..<tileSize { rowDst[x] = src32[x * xStride] }
                        }
                    }
                }
            }
        }

        readChannel(0, into: &r)
        readChannel(1, into: &g)
        readChannel(2, into: &b)
    }
}
