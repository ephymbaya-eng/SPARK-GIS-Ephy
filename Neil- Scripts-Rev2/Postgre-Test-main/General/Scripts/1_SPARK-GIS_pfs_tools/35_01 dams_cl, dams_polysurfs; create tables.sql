---change the schema name from "public" to your schema
CREATE TABLE IF NOT EXISTS public.dams_cl (
	id serial4 NOT NULL,
	"name" varchar(30) NULL,
	us_1v_xh numeric(11, 2) NULL,
	ds_1v_xh numeric(11, 2) NULL,
	crest_width_m numeric(11, 2) NULL,
	freeboard numeric(11, 2) NULL,
	fsl numeric(11, 2) NULL,
	rock_bgl_m float4 NULL,
	vert_top_face_m float4 NULL,
	geom public.geometry(linestring) NULL,
	CONSTRAINT project_contours_new_pkey PRIMARY KEY (id)
);
---change the schema name from "public" to your schema

CREATE TABLE IF NOT EXISTS public.dams_polysurfs (
	id int4 NULL,
	rock_bgl_m float4 NULL,
	vol_dam_net_m3 int4 NULL,
	fdn_area_m2 int4 NULL,	
	geom_dam_buff_pg public.geometry NULL,
	geom_dam_full_ps public.geometry NULL,
	length_dam_cl_pl_net float4 NULL,
	dam_height_above_fdn float4 NULL,	
	geom_rock_tin public.geometry NULL,
	geom_rock_ps public.geometry NULL,
	geom_dam_net_ps public.geometry NULL,
	geom_dam_cl_net public.geometry NULL,
	CONSTRAINT fk_id FOREIGN KEY (id) REFERENCES public.dams_cl (id)
);