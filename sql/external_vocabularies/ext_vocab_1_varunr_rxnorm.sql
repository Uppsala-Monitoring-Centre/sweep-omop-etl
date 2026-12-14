-- VARUNR - RxNorm + RxNorm extensions conversion script 
-- Maps VARUNR to RxNorm and RxNorm Extension through externally sourced NPLID mapping file (loaded into nplid_rxnorm
-- by 02_setup_ext_vocab.R), matching on product name + form + strength.
-- When the exact match gives no standard Drug concept, the (VARUNR, ATC) pair falls back on the
-- ATC code of the dispensing record (see "ATC fallback" below).
-- This script creates the 'varunr_to_concept_final' table to be used in the OMOP mapping pipeline,
-- one row per (VARUNR, ATC) pair dispensed in LMED, with drug_source_value (varunr) and atc (the
-- mapping key), drug_concept_id, mapping_method, produkt, and descriptors
-- Placeholders: {{INPUT_SCHEMA}}, {{EXT_VOCAB_SCHEMA}}, {{CDM_SCHEMA}}


-- Create a RxNorm + RxNorm extensions mapping vocabulary
-- Product descriptors per VARUNR, taken from the input lmed table. This replaces
-- clean.produkt_db, which no longer exists and was a SELECT DISTINCT of the same
-- columns from raw lmed.
-- - produkt, styrkalf, and lform are the variables actually used for the mapping
-- - varunr, and subnamn are stored for convenience, but don't have a role in the mapping
-- temp_produkt is only needed while this script runs, so it is a TEMP table
-- (dropped automatically at the end of the session). Earlier versions created it
-- as a permanent table in the external vocabulary schema: drop that leftover.
DROP TABLE IF EXISTS {{EXT_VOCAB_SCHEMA}}.temp_produkt;
DROP TABLE IF EXISTS pg_temp.temp_produkt;

CREATE TEMP TABLE temp_produkt AS
SELECT DISTINCT
    varunr::TEXT AS varunr,
    produkt,
    lform,
    styrkalf,
    subnamn
FROM {{INPUT_SCHEMA}}.lmed
WHERE varunr IS NOT NULL;

-- Remove trademarks from 'produkt' to match with externally sourced NPLID mapping file 
UPDATE pg_temp.temp_produkt
SET produkt = REPLACE(produkt, '®', '');
-- replace , with . in styrkalf for marchting with externally sourced NPLID mapping file 
UPDATE pg_temp.temp_produkt
SET styrkalf = REPLACE(styrkalf, ',', '.');

-- Create ext_vocab.varunr_rxnorm with produkt rows that are mapped to RxNorm + RxNorm extensions by externally sourced NPLID mapping file
DROP TABLE IF EXISTS {{EXT_VOCAB_SCHEMA}}.varunr_rxnorm;

CREATE TABLE {{EXT_VOCAB_SCHEMA}}.varunr_rxnorm AS
SELECT DISTINCT
   v.varunr,
   v.produkt,
   v.lform,
   v.styrkalf,
   n.src_desc_raw_product_name,
   n.src_desc_formtext_sv,
   n.src_desc_strengthtext_original
FROM pg_temp.temp_produkt v
INNER JOIN {{EXT_VOCAB_SCHEMA}}.nplid_rxnorm n
  ON v.produkt = n.src_desc_raw_product_name
 AND v.lform = n.src_desc_formtext_sv
 AND v.styrkalf = n.src_desc_strengthtext_original;

-- Store unmapped rows 
DROP TABLE IF EXISTS {{EXT_VOCAB_SCHEMA}}.varunr_rxnorm_out;

CREATE TABLE {{EXT_VOCAB_SCHEMA}}.varunr_rxnorm_out AS
SELECT DISTINCT
   v.varunr,
   v.produkt,
   v.lform,
   v.styrkalf
FROM pg_temp.temp_produkt v
WHERE NOT EXISTS (
	SELECT 1
	FROM {{EXT_VOCAB_SCHEMA}}.varunr_rxnorm m
	WHERE m.varunr = v.varunr
);


----------------------------------------------------------------------
-- Build ext_vocab.varunr_to_concept for OMOP mapping 
----------------------------------------------------------------------
-- Build mapping table including RxNorm related field (from externally sourced NPLID mapping file)
DROP TABLE IF EXISTS {{EXT_VOCAB_SCHEMA}}.varunr_to_concept;

CREATE TABLE {{EXT_VOCAB_SCHEMA}}.varunr_to_concept AS
SELECT DISTINCT ON(
	v.varunr
)
	v.varunr, 
	n.dst_val::INTEGER AS drug_concept_id, -- OMOP target
	v.varunr AS drug_source_value,
	v.produkt,
	v.lform,
	v.styrkalf, 
	n.dst_desc, -- keep for debugging
	n.dst_class, -- keep for debugging
	n.dst_vocab -- keep for debugging
FROM pg_temp.temp_produkt v
INNER JOIN {{EXT_VOCAB_SCHEMA}}.nplid_rxnorm n
	ON v.produkt = n.src_desc_raw_product_name
	AND v.lform = n.src_desc_formtext_sv
	AND v.styrkalf = n.src_desc_strengthtext_original
ORDER BY 
	v.varunr, 
	CASE 
		WHEN n.dst_class = 'Clinical Drug' THEN 1
		WHEN n.dst_class = 'Clinical Drug Comp' THEN 2
		WHEN n.dst_class = 'Clinical Drug Form' THEN 3
		WHEN n.dst_class = 'Ingredient' THEN 4
	END; -- hierarchical fallback approach: when the best mapping exists, use Clinical Drug, otherise fallback to less complete mappings

-- varunr_to_concept_unmapped was replaced by the mapping_method column of
-- varunr_to_concept_final: drop the leftover of earlier versions
DROP TABLE IF EXISTS {{EXT_VOCAB_SCHEMA}}.varunr_to_concept_unmapped;


----------------------------------------------------------------------
-- ATC fallback
----------------------------------------------------------------------
-- When the exact match above gives no standard Drug concept (VARUNR not in the
-- NPLID mapping file, or its target no longer standard), the mapping falls back
-- on the ATC code of the dispensing record. The key is therefore the pair
-- (VARUNR, ATC). Levels, from most to least detailed: the first that gives
-- exactly one concept wins.
--   1 atc_form_strength : the one Clinical Drug that the NPLID mapping file
--                         gives for other products with the same ATC, form and strength
--   2 atc_form          : the one Clinical Drug Form of the products with the
--                         same ATC and form
--   3 atc_ingredient    : the one standard Ingredient of the ATC code, reached
--                         both through 'ATC - RxNorm pr lat' and concept_ancestor.
--                         Combination ATC codes (several ingredients through
--                         concept_ancestor) get no answer.

-- Text normalisation for comparing forms and strengths: lower case, no
-- whitespace, no (R) / (TM) signs, decimal comma -> point.
CREATE OR REPLACE FUNCTION pg_temp.ev_norm(x TEXT) RETURNS TEXT
LANGUAGE sql IMMUTABLE AS $$
    SELECT lower(regexp_replace(replace(COALESCE(x, ''), ',', '.'),
                                '[[:space:]' || chr(174) || chr(8482) || ']', '', 'g'))
$$;

-- One row per (VARUNR, ATC) pair dispensed. atc keeps the raw LMED value
-- ('' when missing), so that 05_lmed_to_drug_exposure.sql can join on it
-- directly. atc_n is the cleaned code used for the lookups.
DROP TABLE IF EXISTS pg_temp.temp_varunr_atc;

CREATE TEMP TABLE temp_varunr_atc AS
SELECT DISTINCT
    varunr::TEXT                 AS varunr,
    COALESCE(atc::TEXT, '')      AS atc,
    upper(trim(atc::TEXT))       AS atc_n
FROM {{INPUT_SCHEMA}}.lmed
WHERE varunr IS NOT NULL;

-- Descriptors per VARUNR (one row each), normalised for the lookups
DROP TABLE IF EXISTS pg_temp.temp_varunr_desc;

CREATE TEMP TABLE temp_varunr_desc AS
SELECT DISTINCT ON (varunr)
    varunr, produkt, lform, styrkalf,
    pg_temp.ev_norm(lform)    AS form_n,
    pg_temp.ev_norm(styrkalf) AS strength_n
FROM pg_temp.temp_produkt
ORDER BY varunr, produkt, lform, styrkalf;

-- Exact match result per VARUNR, kept only if its target is a standard Drug concept
DROP TABLE IF EXISTS pg_temp.temp_exact;

CREATE TEMP TABLE temp_exact AS
SELECT m.varunr::TEXT AS varunr, m.drug_concept_id, m.dst_class
FROM {{EXT_VOCAB_SCHEMA}}.varunr_to_concept m
INNER JOIN {{CDM_SCHEMA}}.concept c
    ON c.concept_id = m.drug_concept_id
   AND c.domain_id = 'Drug'
   AND c.standard_concept = 'S';

-- NPLID mapping file, one row per (ATC, form, strength, target), with the
-- Clinical concept used by levels 1-2 (clin_id) and its Clinical Drug Form (cdf_id)
DROP TABLE IF EXISTS pg_temp.temp_nplid_clin;

CREATE TEMP TABLE temp_nplid_clin AS
WITH nplid AS (
    SELECT DISTINCT
        upper(trim(atc))                                     AS atc_n,
        pg_temp.ev_norm(src_desc_formtext_sv)                AS form_n,
        pg_temp.ev_norm(src_desc_strengthtext_original)      AS strength_n,
        CASE WHEN trim(dst_val) ~ '^[0-9]+$' THEN trim(dst_val)::INTEGER END AS target_id
    FROM {{EXT_VOCAB_SCHEMA}}.nplid_rxnorm
),
tgt AS (
    SELECT n.atc_n, n.form_n, n.strength_n, n.target_id, c.concept_class_id AS target_class
    FROM nplid n
    INNER JOIN {{CDM_SCHEMA}}.concept c
        ON c.concept_id = n.target_id
       AND c.domain_id = 'Drug'
       AND c.standard_concept = 'S'
),
clin AS (
    SELECT atc_n, form_n, strength_n, target_id AS clin_id
    FROM tgt
    WHERE target_class IN ('Clinical Drug', 'Clinical Drug Comp', 'Clinical Drug Form')
    UNION
    SELECT t.atc_n, t.form_n, t.strength_n, c2.concept_id
    FROM tgt t
    INNER JOIN {{CDM_SCHEMA}}.concept_relationship cr
        ON cr.concept_id_1 = t.target_id
       AND cr.relationship_id = 'Tradename of'
       AND cr.invalid_reason IS NULL
    INNER JOIN {{CDM_SCHEMA}}.concept c2
        ON c2.concept_id = cr.concept_id_2
       AND c2.domain_id = 'Drug'
       AND c2.standard_concept = 'S'
       AND c2.concept_class_id IN ('Clinical Drug', 'Clinical Drug Comp', 'Clinical Drug Form')
    WHERE t.target_class IN ('Branded Drug', 'Branded Drug Comp', 'Branded Drug Form')
),
clin_class AS (
    SELECT cl.*, c.concept_class_id AS clin_class
    FROM clin cl
    INNER JOIN {{CDM_SCHEMA}}.concept c
        ON c.concept_id = cl.clin_id
),
cdf AS (
    SELECT ca.descendant_concept_id AS clin_id, f.concept_id AS cdf_id
    FROM {{CDM_SCHEMA}}.concept_ancestor ca
    INNER JOIN {{CDM_SCHEMA}}.concept f
        ON f.concept_id = ca.ancestor_concept_id
       AND f.concept_class_id = 'Clinical Drug Form'
       AND f.standard_concept = 'S'
    WHERE ca.descendant_concept_id IN (SELECT clin_id FROM clin_class WHERE clin_class = 'Clinical Drug')
)
SELECT
    cc.atc_n, cc.form_n, cc.strength_n, cc.clin_id, cc.clin_class,
    CASE WHEN cc.clin_class = 'Clinical Drug Form' THEN cc.clin_id ELSE cdf.cdf_id END AS cdf_id
FROM clin_class cc
LEFT JOIN cdf
    ON cdf.clin_id = cc.clin_id;

-- Level 1 candidates: ATC + form + strength -> number of distinct Clinical Drugs
DROP TABLE IF EXISTS pg_temp.temp_fb_level1;

CREATE TEMP TABLE temp_fb_level1 AS
SELECT atc_n, form_n, strength_n,
       COUNT(DISTINCT clin_id) AS n_concepts, MIN(clin_id) AS concept_id
FROM pg_temp.temp_nplid_clin
WHERE clin_class = 'Clinical Drug'
  AND form_n <> ''
  AND strength_n <> ''
GROUP BY atc_n, form_n, strength_n;

-- Level 2 candidates: ATC + form -> number of distinct Clinical Drug Forms
DROP TABLE IF EXISTS pg_temp.temp_fb_level2;

CREATE TEMP TABLE temp_fb_level2 AS
SELECT atc_n, form_n,
       COUNT(DISTINCT cdf_id) AS n_concepts, MIN(cdf_id) AS concept_id
FROM pg_temp.temp_nplid_clin
WHERE cdf_id IS NOT NULL
  AND form_n <> ''
GROUP BY atc_n, form_n;

-- Level 3 candidates: ATC code -> standard Ingredients through 'ATC - RxNorm pr
-- lat' (n_ing_rel) and through concept_ancestor (n_ing_anc)
DROP TABLE IF EXISTS pg_temp.temp_fb_level3;

CREATE TEMP TABLE temp_fb_level3 AS
WITH atc AS (
    SELECT c.concept_code AS atc_n, c.concept_id AS atc_concept_id
    FROM {{CDM_SCHEMA}}.concept c
    WHERE c.vocabulary_id = 'ATC'
      AND c.concept_class_id = 'ATC 5th'
      AND c.concept_code IN (SELECT DISTINCT atc_n FROM pg_temp.temp_varunr_atc)
),
rel AS (
    SELECT a.atc_n, COUNT(DISTINCT i.concept_id) AS n_ing_rel, MIN(i.concept_id) AS ing_id
    FROM atc a
    INNER JOIN {{CDM_SCHEMA}}.concept_relationship cr
        ON cr.concept_id_1 = a.atc_concept_id
       AND cr.relationship_id = 'ATC - RxNorm pr lat'
       AND cr.invalid_reason IS NULL
    INNER JOIN {{CDM_SCHEMA}}.concept i
        ON i.concept_id = cr.concept_id_2
       AND i.domain_id = 'Drug'
       AND i.standard_concept = 'S'
       AND i.concept_class_id = 'Ingredient'
    GROUP BY a.atc_n
),
anc AS (
    SELECT a.atc_n, COUNT(DISTINCT i.concept_id) AS n_ing_anc
    FROM atc a
    INNER JOIN {{CDM_SCHEMA}}.concept_ancestor ca
        ON ca.ancestor_concept_id = a.atc_concept_id
    INNER JOIN {{CDM_SCHEMA}}.concept i
        ON i.concept_id = ca.descendant_concept_id
       AND i.domain_id = 'Drug'
       AND i.standard_concept = 'S'
       AND i.concept_class_id = 'Ingredient'
    GROUP BY a.atc_n
)
SELECT rel.atc_n, rel.ing_id AS concept_id
FROM rel
INNER JOIN anc
    ON anc.atc_n = rel.atc_n
WHERE rel.n_ing_rel = 1
  AND anc.n_ing_anc = 1;


----------------------------------------------------------------------
-- Final mapping table, one row per (VARUNR, ATC) pair dispensed
----------------------------------------------------------------------
-- mapping_method: exact, atc_form_strength, atc_form, atc_ingredient, or none
-- (drug_concept_id 0). dst_class is the class of the NPLID mapping file target
-- (exact match only).
DROP TABLE IF EXISTS {{EXT_VOCAB_SCHEMA}}.varunr_to_concept_final;

CREATE TABLE {{EXT_VOCAB_SCHEMA}}.varunr_to_concept_final AS
SELECT
    p.varunr                                                      AS drug_source_value,
    p.atc,
    CASE
        WHEN e.drug_concept_id IS NOT NULL THEN e.drug_concept_id
        WHEN l1.n_concepts = 1             THEN l1.concept_id
        WHEN l2.n_concepts = 1             THEN l2.concept_id
        WHEN l3.concept_id IS NOT NULL     THEN l3.concept_id
        ELSE 0
    END::INTEGER                                                  AS drug_concept_id,
    CASE
        WHEN e.drug_concept_id IS NOT NULL THEN 'exact'
        WHEN l1.n_concepts = 1             THEN 'atc_form_strength'
        WHEN l2.n_concepts = 1             THEN 'atc_form'
        WHEN l3.concept_id IS NOT NULL     THEN 'atc_ingredient'
        ELSE 'none'
    END                                                           AS mapping_method,
    d.produkt::TEXT                                               AS produkt,
    d.lform,
    d.styrkalf,
    e.dst_class
FROM pg_temp.temp_varunr_atc p
LEFT JOIN pg_temp.temp_varunr_desc d
    ON d.varunr = p.varunr
LEFT JOIN pg_temp.temp_exact e
    ON e.varunr = p.varunr
LEFT JOIN pg_temp.temp_fb_level1 l1
    ON l1.atc_n = p.atc_n
   AND l1.form_n = d.form_n
   AND l1.strength_n = d.strength_n
LEFT JOIN pg_temp.temp_fb_level2 l2
    ON l2.atc_n = p.atc_n
   AND l2.form_n = d.form_n
LEFT JOIN pg_temp.temp_fb_level3 l3
    ON l3.atc_n = p.atc_n;