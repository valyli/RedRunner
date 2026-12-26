// UI 模糊背景（替代原版 UI/Blur 材质）：取屏幕纹理的模糊 mip，再乘图片颜色。
shader_type canvas_item;
uniform sampler2D screen_tex : hint_screen_texture, filter_linear_mipmap;
uniform float lod = 3.0;
void fragment() {
	vec4 bg = textureLod(screen_tex, SCREEN_UV, lod);
	vec4 t = texture(TEXTURE, UV);
	COLOR = vec4(bg.rgb * COLOR.rgb, t.a * COLOR.a);
}
