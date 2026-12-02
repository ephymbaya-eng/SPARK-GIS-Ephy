--for table with exisiting sequential column (e.g. serial) :
ALTER TABLE river_cl2 ADD CONSTRAINT pk_ID PRIMARY KEY (id)

-- for DDL ONLY: 
		id serial PRIMARY KEY
		
--IF there IS SOME issue WITH setting this up, it can be recreated AS follows (claude.ai) :
--create a new sequence
CREATE SEQUENCE cand_projects_id_seq START WITH 1
INCREMENT BY 1 OWNED BY cand_projects.id; --the table that it relates to. 


-- Set the column default to use the sequence
ALTER TABLE project_contours_new ALTER COLUMN id SET DEFAULT nextval('project_contours_new_id_seq');

-- Set sequence to start after existing data (if any)
SELECT setval('project_contours_new_id_seq', COALESCE((SELECT MAX(id) FROM project_contours_new), 0) + 1);

-- Addd an fk to existing table with existing pk. 
ALTER TABLE balui.cand_reservoirs ADD CONSTRAINT fk_cp_id FOREIGN KEY (cp_id) REFERENCES cand_projects(id);

--add fk that will delete refernced line if primary key is deleted. 
ALTER TABLE png.dams_polysurfs ADD CONSTRAINT fk_id FOREIGN KEY (id) REFERENCES dams_cl(id) ON DELETE CASCADE

