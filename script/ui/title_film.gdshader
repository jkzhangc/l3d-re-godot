shader_type canvas_item;
render_mode unshaded;

// 仅在标题取景层上压低饱和度，后绘制的菜单保留原色。
uniform sampler2D backdrop : hint_screen_texture, repeat_disable, filter_nearest;
void fragment() {
	vec2 p = UV - vec2(0.61, 0.56);
	float edge = smoothstep(0.07, 0.33, dot(p,p));
	float bottom = smoothstep(0.79, 1.0, UV.y);
	float grain = fract(52.982 * fract(dot(floor(FRAGCOORD.xy), vec2(0.06711, 0.00584))));
	vec3 scene = textureLod(backdrop, SCREEN_UV, 0.0).rgb;
	float luma = dot(scene, vec3(0.299, 0.587, 0.114));
	scene = mix(vec3(luma) * vec3(1.03, 0.99, 1.0), scene, 0.26);
	float shade = mix(COLOR.a, 0.99, max(edge, bottom * 0.96));
	COLOR = vec4(mix(scene, COLOR.rgb, shade) + (grain - 0.5) * 0.028, 1.0);
}
