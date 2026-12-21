// Melt.swift: the Melt style. Hears the beat, and draws the cover under a thin layer of liquid.
import AppKit
import AudioToolbox
import CoreAudio
import Metal

// MARK: - Hearing the beat

/// Listens to the Mac's sound for drum hits. Nothing is recorded, saved or sent.
final class BeatEar: @unchecked Sendable {
    struct Beat {
        var at: Date
        var strength: Double
    }

    private let lock = NSLock()
    private var recent: [Beat] = []
    private var loudest: Float = 0
    private var counted = 0

    private let control = DispatchQueue(label: "Musea.ear.control")
    private let sound = DispatchQueue(label: "Musea.ear.sound", qos: .userInteractive)
    private var finder = BeatFinder()          // used only on the sound queue
    private var rate = 48_000.0

    // Used only on the control queue.
    private var tap = AudioObjectID(kAudioObjectUnknown)
    private var device = AudioObjectID(kAudioObjectUnknown)
    private var proc: AudioDeviceIOProcID?
    private var output = ""
    private var target: pid_t?

    /// `music` is the Music app's process. With nil, all of the Mac's sound is heard instead.
    func start(music: pid_t?) {
        control.async {
            self.target = music
            self.close()
            self.open()
        }
    }

    func stop() {
        control.async { self.close() }
        lock.lock()
        recent = []
        loudest = 0
        lock.unlock()
    }

    /// Starts again if the sound moved, for example to headphones.
    func followOutput() {
        control.async {
            guard self.proc != nil, let now = BeatEar.outputName(), now != self.output else { return }
            log("ear: sound output changed")
            self.close()
            self.open()
        }
    }

    func heard() -> (beats: [Beat], loudest: Float) {
        lock.lock()
        defer { lock.unlock() }
        return (recent, loudest)
    }

    /// Beats counted since the last time this was asked.
    func takeCount() -> Int {
        lock.lock()
        defer { counted = 0; lock.unlock() }
        return counted
    }

    private func open() {
        guard let name = BeatEar.outputName() else { log("ear: no sound output"); return }
        output = name
        let description: CATapDescription
        if let pid = target, let object = BeatEar.processObject(pid) {
            description = CATapDescription(stereoMixdownOfProcesses: [object])
        } else {
            description = CATapDescription(stereoGlobalTapButExcludeProcesses: [])
        }
        let id = UUID()
        description.uuid = id
        description.muteBehavior = .unmuted
        var result = AudioHardwareCreateProcessTap(description, &tap)
        guard result == noErr else { log("ear: tap failed \(result)"); tap = AudioObjectID(kAudioObjectUnknown); return }

        var address = BeatEar.address(kAudioTapPropertyFormat)
        var format = AudioStreamBasicDescription()
        var size = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
        if AudioObjectGetPropertyData(tap, &address, 0, nil, &size, &format) == noErr, format.mSampleRate > 0 {
            rate = format.mSampleRate
        }

        let parts: [String: Any] = [
            kAudioAggregateDeviceNameKey: "Muséa Beat",
            kAudioAggregateDeviceUIDKey: UUID().uuidString,
            kAudioAggregateDeviceMainSubDeviceKey: name,
            kAudioAggregateDeviceIsPrivateKey: true,
            kAudioAggregateDeviceIsStackedKey: false,
            kAudioAggregateDeviceTapAutoStartKey: true,
            kAudioAggregateDeviceSubDeviceListKey: [[kAudioSubDeviceUIDKey: name]],
            kAudioAggregateDeviceTapListKey: [[kAudioSubTapUIDKey: id.uuidString,
                                               kAudioSubTapDriftCompensationKey: true]]
        ]
        result = AudioHardwareCreateAggregateDevice(parts as CFDictionary, &device)
        guard result == noErr else { log("ear: device failed \(result)"); close(); return }
        result = AudioDeviceCreateIOProcIDWithBlock(&proc, device, sound) { [weak self] _, input, _, _, _ in
            self?.take(input)
        }
        guard result == noErr, proc != nil else { log("ear: listener failed \(result)"); close(); return }
        result = AudioDeviceStart(device, proc)
        log("ear: listening to \(target == nil ? "all sound" : "Music"), result=\(result), rate=\(rate)")
        if result != noErr { close() }
    }

    private func close() {
        let unknown = AudioObjectID(kAudioObjectUnknown)
        if device != unknown {
            if let proc {
                AudioDeviceStop(device, proc)
                AudioDeviceDestroyIOProcID(device, proc)
            }
            AudioHardwareDestroyAggregateDevice(device)
        }
        if tap != unknown { AudioHardwareDestroyProcessTap(tap) }
        proc = nil
        device = unknown
        tap = unknown
    }

    private func take(_ input: UnsafePointer<AudioBufferList>) {
        let list = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: input))
        guard let buffer = list.last, let raw = buffer.mData else { return }
        let channels = max(1, Int(buffer.mNumberChannels))
        let frames = Int(buffer.mDataByteSize) / MemoryLayout<Float>.size / channels
        let samples = UnsafePointer(raw.assumingMemoryBound(to: Float.self))
        var peak: Float = 0
        for i in stride(from: 0, to: frames * channels, by: 8) { peak = max(peak, abs(samples[i])) }
        let beat = finder.listen(samples, frames: frames, channels: channels, rate: rate)
        lock.lock()
        loudest = max(loudest, peak)
        if let beat {
            recent.append(Beat(at: Date(), strength: beat))
            if recent.count > 3 { recent.removeFirst() }
            counted += 1
        }
        lock.unlock()
    }

    private static func address(_ what: AudioObjectPropertySelector) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: what, mScope: kAudioObjectPropertyScopeGlobal,
                                   mElement: kAudioObjectPropertyElementMain)
    }

    private static func outputName() -> String? {
        var where1 = address(kAudioHardwarePropertyDefaultOutputDevice)
        var device = AudioObjectID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &where1, 0, nil, &size, &device) == noErr,
              device != AudioObjectID(kAudioObjectUnknown) else { return nil }
        var where2 = address(kAudioDevicePropertyDeviceUID)
        var name: Unmanaged<CFString>?
        size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(device, &where2, 0, nil, &size, &name) == noErr else { return nil }
        return name?.takeRetainedValue() as String?
    }

    private static func processObject(_ pid: pid_t) -> AudioObjectID? {
        var place = address(kAudioHardwarePropertyTranslatePIDToProcessObject)
        var wanted = pid
        var object = AudioObjectID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        let result = AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &place,
                                                UInt32(MemoryLayout<pid_t>.size), &wanted, &size, &object)
        return result == noErr && object != AudioObjectID(kAudioObjectUnknown) ? object : nil
    }
}

// MARK: - Drawing the liquid

/// A line of lyrics as a picture: red holds the letters, green says which word is where.
struct MeltLine {
    var index: Int             // -1 is the song title, -2 the three dots of a musical break
    var words: [RowWord]
    var picture: MTLTexture
    var halfWidth: Double, halfHeight: Double
}

final class MeltPainter {
    private let device: MTLDevice
    private let queue: MTLCommandQueue
    private let pipeline: MTLRenderPipelineState
    private let fogPipeline: MTLRenderPipelineState
    private let sampler: MTLSamplerState
    private let blank: MTLTexture
    private var soft: MTLTexture?, clear: MTLTexture?, canvas: MTLTexture?

    init?() {
        guard let device = MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue() else {
            log("melt: no graphics device")
            return nil
        }
        do {
            let library = try device.makeLibrary(source: MeltPainter.source, options: nil)
            let plan = MTLRenderPipelineDescriptor()
            plan.vertexFunction = library.makeFunction(name: "corners")
            plan.fragmentFunction = library.makeFunction(name: "melt")
            plan.colorAttachments[0].pixelFormat = .rgba8Unorm
            pipeline = try device.makeRenderPipelineState(descriptor: plan)
            plan.fragmentFunction = library.makeFunction(name: "fog")
            fogPipeline = try device.makeRenderPipelineState(descriptor: plan)
        } catch {
            log("melt: \(error)")
            return nil
        }
        let sampling = MTLSamplerDescriptor()
        sampling.minFilter = .linear
        sampling.magFilter = .linear
        sampling.sAddressMode = .clampToEdge
        sampling.tAddressMode = .clampToEdge
        guard let sampler = device.makeSamplerState(descriptor: sampling),
              let blank = MeltPainter.upload([0, 0, 0, 255], 1, 1, device) else { return nil }
        self.device = device
        self.queue = queue
        self.sampler = sampler
        self.blank = blank
    }

    private static func upload(_ bytes: [UInt8], _ width: Int, _ height: Int, _ device: MTLDevice) -> MTLTexture? {
        guard width > 0, height > 0, bytes.count >= width * height * 4 else { return nil }
        let plan = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Unorm, width: width, height: height, mipmapped: false)
        plan.usage = .shaderRead
        let texture = device.makeTexture(descriptor: plan)
        bytes.withUnsafeBytes { raw in
            if let start = raw.baseAddress {
                texture?.replace(region: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0, withBytes: start, bytesPerRow: width * 4)
            }
        }
        return texture
    }

    /// Square pictures, RGBA.
    func setPhoto(soft softBytes: [UInt8], clear clearBytes: [UInt8]) {
        let a = Int(Double(softBytes.count / 4).squareRoot()), b = Int(Double(clearBytes.count / 4).squareRoot())
        soft = MeltPainter.upload(softBytes, a, a, device)
        clear = MeltPainter.upload(clearBytes, b, b, device)
    }

    static func font(_ size: Double) -> NSFont { Typeface.make(size: size, weight: .bold, italic: false, own: .default) }

    static func width(_ word: String) -> Double {
        Double(NSAttributedString(string: word, attributes: [.font: font(100)]).size().width)
    }

    /// Draws a line once. The shader then moves and lights each word by itself.
    func line(_ index: Int, words: [RowWord], screen: CGSize, scale: Double) -> MeltLine? {
        let width = Int(Double(screen.width) * scale), height = Int(Double(screen.height) * scale)
        guard width > 0, height > 0, let space = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        var bytes = [UInt8](repeating: 0, count: width * height * 4)
        var left = Double(screen.width), right = 0.0, top = Double(screen.height), bottom = 0.0
        let drawn: Bool = bytes.withUnsafeMutableBytes { buffer -> Bool in
            guard let g = CGContext(data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8,
                                    bytesPerRow: width * 4, space: space,
                                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            g.scaleBy(x: CGFloat(scale), y: CGFloat(scale))
            g.setShouldSmoothFonts(false)
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(cgContext: g, flipped: false)
            NSColor(srgbRed: 0, green: 0, blue: 0, alpha: 1).setFill()
            NSRect(origin: .zero, size: screen).fill()
            for w in words {
                let code = CGFloat(min(w.index, 43) * 5 + 2) / 255
                let text = index == -2 ? nil : NSAttributedString(string: w.text, attributes: [
                    .font: MeltPainter.font(w.size),
                    .foregroundColor: NSColor(srgbRed: 1, green: code, blue: 0, alpha: 1)
                ])
                let size = text?.size() ?? CGSize(width: w.size * 0.22, height: w.size * 0.22)
                let half = Double(size.width) / 2 + w.size * 0.15
                let middle = Double(screen.height) - w.y
                NSColor(srgbRed: 0, green: code, blue: 0, alpha: 1).setFill()
                NSRect(x: w.x - half, y: middle - w.size * 0.6, width: half * 2, height: w.size * 1.2).fill()
                if let text {
                    text.draw(at: NSPoint(x: w.x - Double(size.width) / 2, y: middle - Double(size.height) / 2))
                } else {
                    NSColor(srgbRed: 1, green: code, blue: 0, alpha: 1).setFill()
                    NSBezierPath(ovalIn: NSRect(x: w.x - Double(size.width) / 2, y: middle - Double(size.height) / 2,
                                                width: Double(size.width), height: Double(size.height))).fill()
                }
                left = min(left, w.x - half); right = max(right, w.x + half)
                top = min(top, w.y - w.size * 0.6); bottom = max(bottom, w.y + w.size * 0.6)
            }
            NSGraphicsContext.restoreGraphicsState()
            return true
        }
        guard drawn, let picture = MeltPainter.upload(bytes, width, height, device) else { return nil }
        return MeltLine(index: index, words: words, picture: picture,
                        halfWidth: max(60, (right - left) / 2), halfHeight: max(40, (bottom - top) / 2))
    }

    /// `values` follow the order of Params in the shader.
    func draw(width: Int, height: Int, values: [SIMD4<Float>], now: MeltLine?, before: MeltLine?, fog: Bool = false) -> CGImage? {
        guard width > 0, height > 0, let soft, let clear else { return nil }
        if canvas?.width != width || canvas?.height != height {
            let plan = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Unorm, width: width, height: height, mipmapped: false)
            plan.usage = .renderTarget
            plan.storageMode = device.hasUnifiedMemory ? .shared : .managed
            canvas = device.makeTexture(descriptor: plan)
        }
        guard let canvas, let buffer = queue.makeCommandBuffer() else { return nil }
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = canvas
        pass.colorAttachments[0].loadAction = .dontCare
        pass.colorAttachments[0].storeAction = .store
        guard let pen = buffer.makeRenderCommandEncoder(descriptor: pass) else { return nil }
        pen.setRenderPipelineState(fog ? fogPipeline : pipeline)
        pen.setFragmentBytes(values, length: MemoryLayout<SIMD4<Float>>.stride * values.count, index: 0)
        pen.setFragmentSamplerState(sampler, index: 0)
        pen.setFragmentTexture(soft, index: 0)
        pen.setFragmentTexture(clear, index: 1)
        pen.setFragmentTexture(now?.picture ?? blank, index: 2)
        pen.setFragmentTexture(before?.picture ?? blank, index: 3)
        pen.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        pen.endEncoding()
        if !device.hasUnifiedMemory, let copy = buffer.makeBlitCommandEncoder() {
            copy.synchronize(resource: canvas)
            copy.endEncoding()
        }
        buffer.commit()
        buffer.waitUntilCompleted()

        var data = Data(count: width * height * 4)
        data.withUnsafeMutableBytes { raw in
            if let start = raw.baseAddress {
                canvas.getBytes(start, bytesPerRow: width * 4, from: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0)
            }
        }
        guard let space = CGColorSpace(name: CGColorSpace.sRGB), let provider = CGDataProvider(data: data as CFData) else { return nil }
        return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
                       space: space, bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }

    /// The liquid effect, in Apple's graphics language.
    private static let source = #"""
// language: metal2.4
#include <metal_stdlib>
#include <simd/simd.h>

using metal::uint;

struct type_2 {
    metal::float4 inner[3];
};
struct type_3 {
    metal::float4 inner[4];
};
struct type_4 {
    metal::float4 inner[11];
};
struct Params {
    metal::float4 screen;
    metal::float4 look;
    metal::float4 text_box;
    metal::float4 line;
    type_2 beats;
    type_3 drops;
    type_4 words;
};

metal::float2 photo_uv(
    metal::float2 p,
    metal::float2 size
) {
    metal::float2 v = ((p - (size * 0.5)) / metal::float2(1500.0)) + metal::float2(1.5);
    return metal::abs((v - (2.0 * metal::floor(v * 0.5))) - metal::float2(1.0));
}

metal::float3 soft(
    metal::float2 p_1,
    metal::float2 size_1,
    metal::sampler smooth_sampler,
    metal::texture2d<float, metal::access::sample> soft_photo
) {
    metal::float2 _e4 = photo_uv(p_1, size_1);
    metal::float4 _e6 = soft_photo.sample(smooth_sampler, _e4, metal::level(0.0));
    return _e6.xyz;
}

metal::float3 crisp(
    metal::float2 p_2,
    metal::float2 size_2,
    metal::sampler smooth_sampler,
    metal::texture2d<float, metal::access::sample> clear_photo
) {
    metal::float2 _e4 = photo_uv(p_2, size_2);
    metal::float4 _e6 = clear_photo.sample(smooth_sampler, _e4, metal::level(0.0));
    return _e6.xyz;
}

metal::float2 warp(
    metal::float2 start,
    float flow
) {
    metal::float2 q = {};
    int i_1 = 1;
    q = start;
    uint2 loop_bound = uint2(4294967295u);
    bool loop_init = true;
    while(true) {
        if (metal::all(loop_bound == uint2(0u))) { break; }
        loop_bound -= uint2(loop_bound.y == 0u, 1u);
        if (!loop_init) {
            int _e40 = i_1;
            i_1 = as_type<int>(as_type<uint>(_e40) + as_type<uint>(1));
        }
        loop_init = false;
        int _e5 = i_1;
        if (_e5 < 5) {
        } else {
            break;
        }
        {
            int _e8 = i_1;
            float n = static_cast<float>(_e8);
            metal::float2 _e10 = q;
            metal::float2 _e18 = q;
            q = _e10 + ((metal::float2(0.5, 0.44) / metal::float2(n)) * metal::sin(((((n * 1.4) * _e18.yx) + metal::float2(flow * 1.1, flow * 0.9)) + (n * metal::float2(1.7, 0.6))) + metal::float2(0.35 * n)));
        }
    }
    metal::float2 _e42 = q;
    return _e42;
}

float height(
    metal::float2 q_1,
    constant Params& u
) {
    float h = {};
    int i_2 = 0;
    int i_3 = 0;
    float flow_1 = u.screen.z;
    metal::float2 _e5 = warp(q_1, flow_1);
    h = 0.34 * (metal::sin((_e5.x * 1.5) + (_e5.y * 0.9)) + (0.5 * metal::sin(((_e5.y * 2.1) - (_e5.x * 0.7)) + (flow_1 * 0.6))));
    float d = metal::length(q_1 - metal::float2(0.0, 0.08));
    uint2 loop_bound_1 = uint2(4294967295u);
    bool loop_init_1 = true;
    while(true) {
        if (metal::all(loop_bound_1 == uint2(0u))) { break; }
        loop_bound_1 -= uint2(loop_bound_1.y == 0u, 1u);
        if (!loop_init_1) {
            int _e79 = i_2;
            i_2 = as_type<int>(as_type<uint>(_e79) + as_type<uint>(1));
        }
        loop_init_1 = false;
        int _e38 = i_2;
        if (_e38 < 3) {
        } else {
            break;
        }
        {
            int _e43 = i_2;
            float age = u.beats.inner[_e43].x;
            float _e47 = h;
            int _e50 = i_2;
            float _e53 = u.beats.inner[_e50].y;
            h = _e47 + (((((_e53 * 0.16) * metal::smoothstep(0.0, 0.12, age)) * metal::exp(-(age) * 2.7)) * metal::exp(-(d) * 0.5)) * metal::sin((d * 8.0) - (age * 10.0)));
        }
    }
    uint2 loop_bound_2 = uint2(4294967295u);
    bool loop_init_2 = true;
    while(true) {
        if (metal::all(loop_bound_2 == uint2(0u))) { break; }
        loop_bound_2 -= uint2(loop_bound_2.y == 0u, 1u);
        if (!loop_init_2) {
            int _e130 = i_3;
            i_3 = as_type<int>(as_type<uint>(_e130) + as_type<uint>(1));
        }
        loop_init_2 = false;
        int _e83 = i_3;
        if (_e83 < 4) {
        } else {
            break;
        }
        {
            int _e88 = i_3;
            float age_1 = u.drops.inner[_e88].z;
            int _e94 = i_3;
            metal::float4 _e96 = u.drops.inner[_e94];
            float e = metal::length(q_1 - _e96.xy);
            float _e100 = h;
            float _e104 = u.look.z;
            h = _e100 + (((((_e104 * 0.085) * metal::smoothstep(0.0, 0.1, age_1)) * metal::exp(-(age_1) * 2.6)) * metal::exp(-(e) * 2.1)) * metal::sin((e * 21.0) - (age_1 * 15.0)));
        }
    }
    float _e132 = h;
    return _e132;
}

metal::float3 richer(
    metal::float3 x,
    float amount
) {
    metal::float3 grey = metal::float3(metal::dot(x, metal::float3(0.3, 0.59, 0.11)));
    return metal::max(metal::mix(grey, x, amount), metal::float3(0.0));
}

float letters(
    metal::float2 p_3,
    metal::float2 size_3,
    metal::sampler smooth_sampler,
    metal::texture2d<float, metal::access::sample> line_now
) {
    metal::float4 _e6 = line_now.sample(smooth_sampler, p_3 / size_3, metal::level(0.0));
    return _e6.x;
}

metal::int2 naga_f2i32(metal::float2 value) {
    return static_cast<metal::int2>(metal::clamp(value, -2147483600.0, 2147483500.0));
}

int naga_f2i32(float value) {
    return static_cast<int>(metal::clamp(value, -2147483600.0, 2147483500.0));
}

int naga_div(int lhs, int rhs) {
    return lhs / metal::select(rhs, 1, (lhs == (-2147483647 - 1) & rhs == -1) | (rhs == 0));
}

int naga_mod(int lhs, int rhs) {
    int divisor = metal::select(rhs, 1, (lhs == (-2147483647 - 1) & rhs == -1) | (rhs == 0));
    return lhs - (lhs / divisor) * divisor;
}

float surfaced(
    metal::float2 p_4,
    metal::float2 size_4,
    constant Params& u,
    metal::texture2d<float, metal::access::sample> line_now
) {
    metal::float2 all = static_cast<metal::float2>(metal::uint2(line_now.get_width(), line_now.get_height()));
    metal::int2 spot = naga_f2i32(metal::clamp((p_4 / size_4) * all, metal::float2(0.0), all - metal::float2(1.0)));
    metal::float4 _e16 = line_now.read(metal::uint2(spot), 0);
    float code = _e16.y * 255.0;
    int word = metal::clamp(naga_f2i32(code / 5.0), 0, 43);
    metal::float4 row = u.words.inner[naga_div(word, 4)];
    int k = naga_mod(word, 4);
    if (k == 0) {
        return row.x;
    }
    if (k == 1) {
        return row.y;
    }
    if (k == 2) {
        return row.z;
    }
    return row.w;
}

struct meltInput {
};
struct meltOutput {
    metal::float4 member [[color(0)]];
};
fragment meltOutput melt(
  metal::float4 place [[position]]
, constant Params& u [[buffer(0)]]
, metal::sampler smooth_sampler [[sampler(0)]]
, metal::texture2d<float, metal::access::sample> soft_photo [[texture(0)]]
, metal::texture2d<float, metal::access::sample> clear_photo [[texture(1)]]
, metal::texture2d<float, metal::access::sample> line_now [[texture(2)]]
, metal::texture2d<float, metal::access::sample> line_before [[texture(3)]]
) {
    metal::float3 col = {};
    float _e4 = u.screen.x;
    float unit = 1440.0 / _e4;
    float _e10 = u.screen.y;
    metal::float2 size_5 = metal::float2(1440.0, _e10 * unit);
    metal::float2 p_5 = place.xy * unit;
    float time = u.screen.w;
    float pulse = u.look.x;
    float melted = u.look.y;
    metal::float2 q_2 = (p_5 - (size_5 * 0.5)) / metal::float2(520.0);
    float _e35 = height(q_2, u);
    float _e39 = height(q_2 + metal::float2(0.006, 0.0), u);
    float _e44 = height(q_2 + metal::float2(0.0, 0.006), u);
    metal::float2 slope = metal::float2(_e39 - _e35, _e44 - _e35) / metal::float2(0.006);
    metal::float3 n_1 = metal::normalize(metal::float3(-(slope), 1.0));
    float _e56 = u.screen.z;
    metal::float2 _e57 = warp(q_2, _e56);
    metal::float2 drift = _e57 - q_2;
    metal::float3 light = metal::float3(-0.45702615, -0.68553925, 0.56671244);
    float shine = metal::max(metal::reflect(-(light), n_1).z, 0.0);
    float edge = metal::pow(metal::max(1.0 - n_1.z, 0.0), 1.6);
    metal::float2 bend = ((-(n_1.xy) * 125.0) + (drift * 46.0)) * melted;
    metal::float3 _e86 = crisp(p_5 + (bend * 0.97), size_5, smooth_sampler, clear_photo);
    metal::float3 _e89 = crisp(p_5 + bend, size_5, smooth_sampler, clear_photo);
    metal::float3 _e94 = crisp(p_5 + (bend * 1.04), size_5, smooth_sampler, clear_photo);
    col = metal::float3(_e86.x, _e89.y, _e94.z);
    metal::float3 _e98 = col;
    metal::float3 _e100 = richer(_e98, 1.18);
    col = _e100 * ((0.68 + (0.4 * metal::dot(n_1, light))) + (0.05 * pulse));
    float gloss = (metal::pow(shine, 46.0) * (0.3 + (0.35 * pulse))) + (metal::pow(shine, 8.0) * 0.07);
    metal::float3 _e125 = soft(p_5 - (bend * 2.0), size_5, smooth_sampler, soft_photo);
    metal::float3 _e127 = richer(_e125, 1.5);
    metal::float3 sheen = (_e127 * edge) * (0.22 + (0.35 * pulse));
    metal::float3 _e134 = col;
    float _e140 = u.look.w;
    col = _e134 + ((metal::float3(gloss) + sheen) * _e140);
    metal::float3 _e143 = col;
    col = _e143 * metal::mix(0.62, 1.0, 1.0 - metal::smoothstep(0.35, 1.25, metal::length((p_5 - (size_5 * 0.5)) / size_5) * 1.35));
    metal::float4 _e162 = u.text_box;
    metal::float2 centre = _e162.xy;
    metal::float4 _e166 = u.text_box;
    metal::float2 half_box = _e166.zw;
    float d_1 = metal::length(metal::abs(p_5 - centre) / (half_box + metal::float2(190.0, 130.0)));
    metal::float3 _e176 = col;
    col = _e176 * (1.0 - (0.36 * (1.0 - metal::smoothstep(0.35, 1.3, d_1))));
    float c = metal::length((p_5 - metal::float2(720.0, size_5.y * 0.14)) / metal::float2(420.0, 190.0));
    metal::float3 _e198 = col;
    col = _e198 * (1.0 - (0.3 * (1.0 - metal::smoothstep(0.2, 1.0, c))));
    metal::float3 _e209 = col;
    metal::float3 _e210 = col;
    col = _e209 / (metal::float3(1.0) + (metal::max(_e210 - metal::float3(0.82), metal::float3(0.0)) * 0.55));
    metal::float2 near = -(n_1.xy) * 5.6;
    metal::float2 deep = (-(n_1.xy) * 24.0) + (metal::float2(metal::sin((p_5.y * 0.027) + (time * 2.2)), metal::cos((p_5.x * 0.019) + (time * 1.9))) * 5.0);
    float _e250 = letters(p_5 + near, size_5, smooth_sampler, line_now);
    float _e252 = surfaced(p_5 + near, size_5, u, line_now);
    float up = _e250 * _e252;
    metal::float2 low = p_5 + deep;
    metal::float2 lower = p_5 + (deep * 1.25);
    float _e258 = letters(low, size_5, smooth_sampler, line_now);
    float _e259 = surfaced(low, size_5, u, line_now);
    float _e265 = letters(lower, size_5, smooth_sampler, line_now);
    float _e266 = surfaced(lower, size_5, u, line_now);
    float _e276 = u.line.x;
    float waiting = (((_e258 * (1.0 - _e259)) * 0.6) + ((_e265 * (1.0 - _e266)) * 0.4)) * _e276;
    float _e281 = u.line.y;
    metal::float2 sink = metal::float2(0.0, 26.0 * _e281);
    metal::float4 _e294 = line_before.sample(smooth_sampler, ((p_5 + (deep * 2.6)) + sink) / size_5, metal::level(0.0));
    metal::float4 _e304 = line_before.sample(smooth_sampler, ((p_5 + (deep * 2.0)) + sink) / size_5, metal::level(0.0));
    float _e312 = u.line.y;
    float gone = ((_e294.x + _e304.x) * 0.5) * (1.0 - _e312);
    metal::float2 above = (p_5 + near) - metal::float2(0.0, 7.0);
    float _e321 = letters(above, size_5, smooth_sampler, line_now);
    float _e322 = surfaced(above, size_5, u, line_now);
    float shadow = _e321 * _e322;
    metal::float3 _e324 = col;
    col = _e324 * (1.0 - ((0.35 * shadow) * (1.0 - up)));
    metal::float3 _e333 = col;
    metal::float3 _e334 = col;
    col = metal::mix(_e333, (_e334 * 1.25) + metal::float3(0.3), waiting * 0.72);
    metal::float3 _e343 = col;
    metal::float3 _e344 = col;
    col = metal::mix(_e343, _e344 + metal::float3(0.55), gone * 0.7);
    metal::float3 _e351 = col;
    col = metal::mix(_e351, metal::float3(0.93 + (0.09 * metal::dot(n_1, light))), up);
    float grain = metal::fract(metal::sin(metal::dot(p_5, metal::float2(12.98, 78.23))) * 43758.5) - 0.5;
    metal::float3 _e369 = col;
    return meltOutput { metal::float4(metal::clamp(_e369 + metal::float3(grain / 255.0), metal::float3(0.0), metal::float3(1.0)), 1.0) };
}

// MARK: Fog: the cover behind a fogged-up window. Sung words are wiped clear, and drops run from them.
float fog_hash(metal::float2 p) { return metal::fract(metal::sin(metal::dot(p, metal::float2(127.1, 311.7))) * 43758.5453); }
float fog_noise(metal::float2 p) {
    metal::float2 i = metal::floor(p), f = metal::fract(p);
    f = f * f * (3.0 - 2.0 * f);
    return metal::mix(metal::mix(fog_hash(i), fog_hash(i + metal::float2(1.0, 0.0)), f.x),
                      metal::mix(fog_hash(i + metal::float2(0.0, 1.0)), fog_hash(i + metal::float2(1.0)), f.x), f.y);
}
float fog_fbm(metal::float2 p) {
    float s = 0.0, a = 0.5;
    for (int i = 0; i < 5; i++) { s += a * fog_noise(p); p = p * 2.03 + metal::float2(1.7, 9.2); a *= 0.5; }
    return s;
}
/// How long ago the word under `p` was sung (below 0: not yet), and how much letter is there.
float fog_age(metal::float2 p, metal::float2 size, constant Params& u, metal::sampler s,
              metal::texture2d<float, metal::access::sample> line, thread float& letter) {
    metal::float4 t = line.sample(s, p / size, metal::level(0.0));
    letter = t.x;
    if (t.y < 0.004) { return -1.0; }
    int idx = metal::clamp(int(metal::round((t.y * 255.0 - 2.0) / 5.0)), 0, 43);
    return u.words.inner[idx / 4][idx % 4];
}

fragment meltOutput fog(
  metal::float4 place [[position]]
, constant Params& u [[buffer(0)]]
, metal::sampler smooth_sampler [[sampler(0)]]
, metal::texture2d<float, metal::access::sample> soft_photo [[texture(0)]]
, metal::texture2d<float, metal::access::sample> clear_photo [[texture(1)]]
, metal::texture2d<float, metal::access::sample> line_now [[texture(2)]]
, metal::texture2d<float, metal::access::sample> line_before [[texture(3)]]
) {
    float unit = 1440.0 / u.screen.x;
    metal::float2 size = metal::float2(1440.0, u.screen.y * unit);
    metal::float2 p = place.xy * unit;
    float t = u.screen.w;
    float pulse = u.look.x;
    metal::float3 sharp = richer(crisp(p, size, smooth_sampler, clear_photo), 1.1);
    float f = 0.80 + 0.14 * fog_fbm(p * 0.0035 + metal::float2(t * 0.03, -t * 0.02)) + 0.06 * pulse;
    metal::float2 w = metal::float2(fog_fbm(p * 0.01 + 3.0), fog_fbm(p * 0.01 + 7.0)) - 0.5;
    metal::float3 haze = metal::mix(soft(p + w * 60.0, size, smooth_sampler, soft_photo), metal::float3(0.88, 0.9, 0.93), 0.42) * 1.08;
    metal::float3 col = metal::mix(sharp * 0.9, haze, f);

    // Little drops of condensation, each a lens.
    metal::float2 g = p / 17.0;
    metal::float2 id = metal::floor(g), fr = metal::fract(g) - 0.5;
    float r = fog_hash(id);
    metal::float2 o = (metal::float2(fog_hash(id + 3.0), fog_hash(id + 7.0)) - 0.5) * 0.5;
    float drop = metal::step(0.62, r) * metal::smoothstep(0.12 + 0.16 * fog_hash(id + 1.0), 0.0, metal::length(fr - o));
    col = metal::mix(col, crisp(p - (fr - o) * 40.0, size, smooth_sampler, clear_photo) * 1.05, drop * 0.85 * f);
    col += drop * 0.10 * metal::smoothstep(0.05, -0.1, fr.y - o.y);

    // The words being sung, wiped clear.
    float letter = 0.0;
    float age = fog_age(p, size, u, smooth_sampler, line_now, letter);
    float wipe = age >= 0.0 ? letter * metal::smoothstep(0.0, 0.45, age) : 0.0;
    // Drops running down from wiped letters, in a few thin columns.
    float column = fog_hash(metal::float2(metal::floor(p.x / 5.0), 9.0));
    if (column > 0.86 && metal::abs(metal::fract(p.x / 5.0) - 0.5) < 0.3) {
        for (int k = 1; k <= 10; k++) {
            float above = 0.0;
            float a = fog_age(p - metal::float2(0.0, float(k) * 16.0), size, u, smooth_sampler, line_now, above);
            if (above > 0.5 && a > 0.6) {
                float len = metal::min(160.0, (a - 0.6) * (30.0 + 40.0 * column));
                if (float(k) * 16.0 < len) { wipe = metal::max(wipe, 0.9 * (1.0 - float(k) * 16.0 / metal::max(len, 1.0))); }
                break;
            }
        }
    }
    float edgeLetter = 0.0;
    float edgeAge = fog_age(p + metal::float2(-2.0, -2.0), size, u, smooth_sampler, line_now, edgeLetter);
    float edge = (edgeAge >= 0.0 ? edgeLetter * metal::smoothstep(0.0, 0.45, edgeAge) : 0.0) - wipe;

    // The line before fogs back over, leaving a faint ghost for a moment.
    float before = line_before.sample(smooth_sampler, p / size, metal::level(0.0)).x;
    float beforeEdge = line_before.sample(smooth_sampler, (p + metal::float2(-2.0, -2.0)) / size, metal::level(0.0)).x - before;
    float back = u.look.y, ghost = u.look.z, shown = u.look.w;
    float clearv = metal::max(wipe, before * (1.0 - back)) * shown;
    col = metal::mix(col, sharp * 0.92, clearv);
    col += metal::max(edge, 0.0) * 0.35 * shown + metal::max(beforeEdge, 0.0) * 0.35 * ghost;
    col -= metal::max(-edge, 0.0) * 0.10 * shown;

    col *= metal::mix(0.72, 1.0, 1.0 - metal::smoothstep(0.35, 1.25, metal::length((p - size * 0.5) / size) * 1.3));
    float grain = metal::fract(metal::sin(metal::dot(p, metal::float2(12.98, 78.23)) + t) * 43758.5) - 0.5;
    return meltOutput { metal::float4(metal::clamp(col + metal::float3(grain / 255.0), metal::float3(0.0), metal::float3(1.0)), 1.0) };
}


struct cornersInput {
};
struct cornersOutput {
    metal::float4 member_1 [[position]];
};
vertex cornersOutput corners(
  uint i [[vertex_id]]
) {
    float x_1 = static_cast<float>((i << 1u) & 2u);
    float y = static_cast<float>(i & 2u);
    return cornersOutput { metal::float4((x_1 * 2.0) - 1.0, 1.0 - (y * 2.0), 0.0, 1.0) };
}
"""#
}
