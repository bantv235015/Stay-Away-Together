shader_type canvas_item;
// Che tối mọi thứ ngoài một hình quạt xuất phát từ nhân vật.
// Gắn vào ColorRect phủ toàn màn hình (game.tscn → VisionLayer/VisionMask).
// game.gd cập nhật center, rect_size, facing, half_angle mỗi khung hình;
// các tham số còn lại chỉnh trực tiếp trong Inspector (Material → Shader Parameters).

uniform vec2 center = vec2(640.0, 360.0);      // vị trí nhân vật trên màn hình (pixel)
uniform vec2 rect_size = vec2(1280.0, 720.0);  // kích thước ColorRect
uniform float facing = 3.14159265;             // hướng nhìn (radian): 0 = phải, PI = trái
uniform float half_angle = 1.30899694;         // nửa góc quạt, 75° = quạt 150°
uniform float inner_radius = 56.0;             // vòng tròn quanh nhân vật luôn nhìn thấy
uniform float edge_softness = 0.04;            // độ mờ mép quạt (radian)
uniform vec4 dark_color : source_color = vec4(0.0, 0.0, 0.0, 1.0);

void fragment() {
	vec2 p = UV * rect_size - center;
	float dist = length(p);
	float ang = atan(p.y, p.x);
	// độ lệch góc so với hướng nhìn, đưa về [0, PI]
	float diff = abs(atan(sin(ang - facing), cos(ang - facing)));
	float in_cone = 1.0 - smoothstep(half_angle - edge_softness, half_angle + edge_softness, diff);
	float near = 1.0 - smoothstep(inner_radius - 8.0, inner_radius, dist);
	float visible = max(in_cone, near);
	COLOR = vec4(dark_color.rgb, dark_color.a * (1.0 - visible));
}
