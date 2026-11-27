// Optional camera barcode scanning for the ingredient scan page.
//
// Manual entry is always the fallback. The button checks for BarcodeDetector
// and a secure context before asking for the camera, reports permission denial
// in the page, and stops every track when a code is found or the hook unmounts.
const BarcodeScanner = {
  mounted() {
    this.scanning = false
    this.frame = null
    this.stream = null
    this.detector = null
    this.button = this.el.querySelector("[data-barcode-scan]")
    this.video = this.el.querySelector("[data-barcode-video]")
    this.status = this.el.querySelector("[data-barcode-status]")

    if (!this.button || !this.video) return

    this.onClick = () => this.toggle()
    this.button.addEventListener("click", this.onClick)
  },

  async toggle() {
    if (this.scanning) this.stop()
    else await this.start()
  },

  async start() {
    this.setStatus("")

    if (!window.isSecureContext) {
      this.setStatus("Camera scanning needs HTTPS or localhost. Type the barcode instead.")
      return
    }

    if (!("BarcodeDetector" in window)) {
      this.setStatus("This browser cannot scan barcodes. Type the barcode instead.")
      return
    }

    if (!navigator.mediaDevices || !navigator.mediaDevices.getUserMedia) {
      this.setStatus("This browser cannot open a camera. Type the barcode instead.")
      return
    }

    try {
      this.detector = new window.BarcodeDetector({
        formats: ["ean_13", "ean_8", "upc_a", "upc_e", "code_128"],
      })
      this.stream = await navigator.mediaDevices.getUserMedia({
        video: {facingMode: {ideal: "environment"}},
        audio: false,
      })

      this.video.srcObject = this.stream
      this.video.hidden = false
      await this.video.play()
      this.scanning = true
      this.button.textContent = "Stop camera"
      this.tick()
    } catch (error) {
      this.stop()
      this.setStatus(this.cameraError(error))
    }
  },

  async tick() {
    if (!this.scanning) return

    try {
      const codes = await this.detector.detect(this.video)
      const value = codes && codes.length > 0 ? codes[0].rawValue : null

      if (value) {
        this.stop()
        this.pushEvent("barcode_scanned", {barcode: value})
        return
      }
    } catch (_error) {
      // A frame can fail while the camera warms up. Keep scanning; the user
      // can always stop and type the code.
    }

    this.frame = window.setTimeout(() => this.tick(), 300)
  },

  cameraError(error) {
    if (error && error.name === "NotAllowedError") {
      return "Camera permission was denied. Type the barcode instead."
    }

    if (error && error.name === "NotFoundError") {
      return "No camera was found. Type the barcode instead."
    }

    return "The camera could not start. Type the barcode instead."
  },

  stop() {
    this.scanning = false
    if (this.frame) window.clearTimeout(this.frame)
    this.frame = null

    if (this.stream) {
      this.stream.getTracks().forEach((track) => track.stop())
      this.stream = null
    }

    if (this.video) {
      this.video.pause()
      this.video.srcObject = null
      this.video.hidden = true
    }

    if (this.button) this.button.textContent = "Scan with camera"
  },

  setStatus(text) {
    if (this.status) this.status.textContent = text
  },

  destroyed() {
    this.stop()
    if (this.button) this.button.removeEventListener("click", this.onClick)
  },
}

export default BarcodeScanner
