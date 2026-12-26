## UIText.cs（继承 Text，没有额外逻辑）。Text 组件转成了 Label 节点，组件脚本通过 go 改它的 text。
class_name UIText
extends UB

var text: String:
	get: return go.text
	set(v): go.text = v
