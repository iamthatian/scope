import SwiftUI

typealias GraphState<T> = SwiftUI.State<T>
enum Kind: String, Decodable, Sendable { case notes }
struct EntityRef { let domain: Kind; let id: UUID }

@main struct GeometryTests {
  static func main() {
    let scene = GraphSnapshot(nodes: [
      .init(key:"a",id:"a",title:"A",state:"linked",domain:.notes,revision:nil,x:0,y:0),
      .init(key:"b",id:"b",title:"B",state:"linked",domain:.notes,revision:nil,x:100,y:0)
    ], edges:[.init(source:"a",target:"b",kind:"related",context:nil,blocking:false,points:[])],
      conflicts:[],width:1600,height:1200,cardWidth:220,cardHeight:154,
      ready:[],order:[],criticalPath:[],criticalMinutes:nil,truncated:false)
    let index = CanvasGeometry(scene)
    let rect = CGRect(x:450,y:10,width:20,height:10)
    precondition(index.nodes.query(rect).isEmpty)
    let (cards,edges) = index.visible(scene,in:rect,motion:BoardMotion(keys:["b"],dx:350,dy:0))
    precondition(cards.map(\.key) == ["b"] && cards.first?.x == 450)
    precondition(edges.first?.points == [[220,77],[450,77]])
    let (group,links) = index.visible(scene,in:rect,motion:BoardMotion(keys:["a","b"],dx:450,dy:0))
    precondition(group.map(\.x) == [450,550] && links.first?.points.isEmpty == true)
    precondition(index.visible(scene,in:rect,motion:nil).0.isEmpty)
    precondition(scene.nodes[1].x == 100)
    print("PASS drag into viewport, connector rerouting, group motion and cancellation")
  }
}
