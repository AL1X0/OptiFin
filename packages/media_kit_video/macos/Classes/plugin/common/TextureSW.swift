#if canImport(Flutter)
  import Flutter
#elseif canImport(FlutterMacOS)
  import FlutterMacOS
#endif

public class TextureSW: NSObject, FlutterTexture, ResizableTextureProtocol {
  public typealias UpdateCallback = () -> Void

  private let handle: OpaquePointer
  private let updateCallback: UpdateCallback
  private var renderContext: OpaquePointer?
  private var textureContexts = SwappableObjectManager<TextureSWContext>(
    objects: [],
    skipCheckArgs: true
  )

  init(
    handle: OpaquePointer,
    updateCallback: @escaping UpdateCallback
  ) {
    self.handle = handle
    self.updateCallback = updateCallback

    super.init()

    DispatchQueue.main.async {
      self.initMPV()
    }
  }

  deinit {
    disposePixelBuffer()
    disposeRenderer()
  }

  public func copyPixelBuffer() -> Unmanaged<CVPixelBuffer>? {
    let textureContext = textureContexts.current
    if textureContext == nil {
      return nil
    }

    return Unmanaged.passRetained(textureContext!.pixelBuffer)
  }

  private func initMPV() {
    // Pointers handed to mpv stay valid until the end of the closure
    let status = MPV_RENDER_API_TYPE_SW.withCString { api -> CInt in
      var params: [mpv_render_param] = [
        mpv_render_param(
          type: MPV_RENDER_PARAM_API_TYPE,
          data: UnsafeMutableRawPointer(mutating: api)
        ),
        mpv_render_param(type: MPV_RENDER_PARAM_INVALID, data: nil),
      ]
      return mpv_render_context_create(&renderContext, handle, &params)
    }
    MPVHelpers.checkError(status)

    mpv_render_context_set_update_callback(
      renderContext,
      { (ctx) in
        let that = unsafeBitCast(ctx, to: TextureSW.self)
        DispatchQueue.main.async {
          that.updateCallback()
        }
      },
      UnsafeMutableRawPointer(Unmanaged.passUnretained(self).toOpaque())
    )
  }

  public func disposeRenderer() {
    if renderContext == nil {
      return
    }

    mpv_render_context_set_update_callback(renderContext, nil, nil)
    mpv_render_context_free(renderContext)
    renderContext = nil
  }

  public func resize(_ size: CGSize) {
    if size.width == 0 || size.height == 0 {
      return
    }

    NSLog("TextureSW: resize: \(size.width)x\(size.height)")
    createPixelBuffer(size)
  }

  private func createPixelBuffer(_ size: CGSize) {
    disposePixelBuffer()

    textureContexts.reinit(
      objects: [
        TextureSWContext(size: size),
        TextureSWContext(size: size),
        TextureSWContext(size: size),
      ],
      skipCheckArgs: true
    )
  }

  private func disposePixelBuffer() {
    textureContexts.reinit(objects: [], skipCheckArgs: true)
  }

  public func render(_ size: CGSize) {
    if renderContext == nil {
      return
    }

    let textureContext = textureContexts.nextAvailable()
    if textureContext == nil {
      return
    }

    CVPixelBufferLockBaseAddress(
      textureContext!.pixelBuffer,
      CVPixelBufferLockFlags(rawValue: 0)
    )
    defer {
      CVPixelBufferUnlockBaseAddress(
        textureContext!.pixelBuffer,
        CVPixelBufferLockFlags(rawValue: 0)
      )
    }

    var ssize: [Int32] = [Int32(size.width), Int32(size.height)]
    var pitch: Int = CVPixelBufferGetBytesPerRow(textureContext!.pixelBuffer)
    let buffer = CVPixelBufferGetBaseAddress(textureContext!.pixelBuffer)

    // Pointers handed to mpv stay valid until the end of the closures: used
    // after them, they could designate memory already reused (random crashes)
    ssize.withUnsafeMutableBytes { ssizePtr in
      withUnsafeMutablePointer(to: &pitch) { pitchPtr in
        "bgr0".withCString { formatPtr in
          var params: [mpv_render_param] = [
            mpv_render_param(
              type: MPV_RENDER_PARAM_SW_SIZE,
              data: ssizePtr.baseAddress
            ),
            mpv_render_param(
              type: MPV_RENDER_PARAM_SW_FORMAT,
              data: UnsafeMutableRawPointer(mutating: formatPtr)
            ),
            mpv_render_param(
              type: MPV_RENDER_PARAM_SW_STRIDE,
              data: UnsafeMutableRawPointer(pitchPtr)
            ),
            mpv_render_param(type: MPV_RENDER_PARAM_SW_POINTER, data: buffer),
            mpv_render_param(type: MPV_RENDER_PARAM_INVALID, data: nil),
          ]
          _ = mpv_render_context_render(renderContext, &params)
        }
      }
    }

    textureContexts.pushAsReady(textureContext!)
  }
}
