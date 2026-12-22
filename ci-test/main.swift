import SceneKit
import Metal
import AppKit
func note(_ s: String) { print("::notice::\(s)") }
guard let device = MTLCreateSystemDefaultDevice() else { print("::error::sem Metal"); exit(1) }
note("GPU \(device.name)")
let overlay = ScanOverlayScene()
let scene = SCNScene()
scene.background.contents = NSColor(red: 0.6, green: 0.55, blue: 0.45, alpha: 1)
let cam = SCNNode(); cam.camera = SCNCamera(); cam.camera!.zNear = 0.01; cam.camera!.zFar = 1000
cam.simdPosition = SIMD3(0.3, 0.2, 0)
scene.rootNode.addChildNode(cam); cam.addChildNode(overlay.veil); overlay.veil.isHidden = false
scene.rootNode.addChildNode(overlay.edgeRoot); overlay.edgeRoot.isHidden = false
// parede em grade, à esquerda, levemente inclinada; stride 12 e índices UInt32 como no ARKit
let n = 40; var v: [Float] = []; var idx: [UInt32] = []
for j in 0...n { for i in 0...n { let x = -3 + 3*Float(i)/Float(n); v += [x, -2 + 4*Float(j)/Float(n), -3 - 0.4*x] } }
for j in 0..<n { for i in 0..<n { let a = UInt32(j*(n+1)+i), b = a+1, c = a+UInt32(n+1), d = c+1; idx += [a,b,c,b,d,c] } }
let mesh = overlay.makeMeshNode(vertices: v.withUnsafeBytes{Data($0)}, vertexCount: v.count/3, vertexStride: 12,
  indices: idx.withUnsafeBytes{Data($0)}, faceCount: idx.count/3, bytesPerIndex: 4)
scene.rootNode.addChildNode(mesh)
var t = matrix_identity_float4x4; t.columns.3 = SIMD4(1, 0, -3, 1)
var r = simd_float4x4(simd_quatf(angle: 0.6, axis: SIMD3(0,1,0))); r.columns.3 = SIMD4(0.9, -0.5, -2.5, 1)
overlay.setEdges(OverlayEdge.rectangle(transform: t, dimensions: SIMD3(1.6,2.2,0)) + OverlayEdge.box(transform: r, dimensions: SIMD3(0.6,0.5,0.4)))
let ren = SCNRenderer(device: device, options: nil); ren.scene = scene; ren.pointOfView = cam
let size = 900
let img = ren.snapshot(atTime: 0, with: CGSize(width: size, height: size), antialiasingMode: .none)
let rep = NSBitmapImageRep(data: img.tiffRepresentation!)!
try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: "overlay.png"))
func stats(_ x0: Int, _ x1: Int, _ y0: Int, _ y1: Int) -> String {
  var white = 0, blue = 0, bg = 0, tot = 0
  for y in y0..<y1 { for x in x0..<x1 { let c = rep.colorAt(x: x, y: y)!; tot += 1
    let (R,G,B) = (c.redComponent, c.greenComponent, c.blueComponent)
    if R > 0.8 && B > 0.8 { white += 1 } else if B > R + 0.1 { blue += 1 } else { bg += 1 } } }
  return "brancos \(100*white/tot)% azul \(100*blue/tot)% fundo \(100*bg/tot)%"
}
note("tamanho \(rep.pixelsWide)")
let w = rep.pixelsWide
note("malha: " + stats(w/20, w*3/10, w*4/10, w*6/10))
note("sem malha: " + stats(w*9/10, w-1, 0, w/10))
