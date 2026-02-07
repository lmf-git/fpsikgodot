shader_type spatial;
render_mode depth_prepass_alpha;

// Original material properties
uniform sampler2D albedo_texture : source_color, filter_linear_mipmap;
uniform vec4 albedo_color : source_color = vec4(1.0);
uniform float metallic : hint_range(0.0, 1.0) = 0.0;
uniform float roughness : hint_range(0.0, 1.0) = 0.5;
uniform sampler2D normal_texture : hint_normal, filter_linear_mipmap;
uniform bool use_normal_map = false;

// Hide settings
uniform float hide_distance = 0.35;
uniform float fade_range = 0.1;

void fragment() {
	// Distance from camera (view space z is negative, so we negate)
	float dist = -VERTEX.z;

	// Only discard in main render, not shadow pass
	// Shadow pass renders from light POV so dist will be different
	if (dist < hide_distance) {
		discard;
	}

	// Optional: fade out near the threshold
	float alpha = smoothstep(hide_distance, hide_distance + fade_range, dist);

	// Sample textures
	vec4 tex = texture(albedo_texture, UV);
	ALBEDO = tex.rgb * albedo_color.rgb;
	ALPHA = tex.a * alpha;

	METALLIC = metallic;
	ROUGHNESS = roughness;

	if (use_normal_map) {
		NORMAL_MAP = texture(normal_texture, UV).rgb;
	}
}
