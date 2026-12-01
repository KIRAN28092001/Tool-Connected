-- MC Aquatic — starter tool categories (copied from ToolConnected).
-- Safe to re-run. Edit or add MC Aquatic-specific categories here before running.
-- image_url values point at icons bundled with the app front end (/tools/*.svg).
insert into public.tool_categories (name, code, description, image_url) values
  ('Compressors', 'CMP', 'Air compressors', '/tools/compressor.svg'),
  ('Extension Cords', 'CRD', 'Heavy-duty extension cords and spider boxes', '/tools/cord.svg'),
  ('Drills', 'DRL', 'Cordless drill/drivers and hammer drills', '/tools/drill.svg'),
  ('Generators', 'GEN', 'Portable and inverter generators', '/tools/generator.svg'),
  ('Grinders', 'GRD', 'Angle grinders and surface grinders', '/tools/grinder.svg'),
  ('Impact Drivers', 'IMP', 'Impact drivers and impact wrenches', '/tools/impact.svg'),
  ('Ladders', 'LAD', 'Step, extension and multi-position ladders', '/tools/ladder.svg'),
  ('Laser Levels', 'LSR', 'Line, rotary and point lasers', '/tools/laser.svg'),
  ('Concrete Mixers', 'MIX', 'Cement and mortar mixers', '/tools/mixer.svg'),
  ('Measuring Tools', 'MSR', 'Tapes, laser measures, levels and wheels', '/tools/measure.svg'),
  ('Nail Guns', 'NLG', 'Framing, finish and brad nailers', '/tools/nailer.svg'),
  ('Safety Equipment', 'SAF', 'Fall protection, respiratory and gas detection', '/tools/safety.svg'),
  ('Saws', 'SAW', 'Circular, reciprocating, miter, cut-off saws', '/tools/saw.svg'),
  ('Welders', 'WLD', 'MIG, stick and engine-drive welders', '/tools/welder.svg')
on conflict (code) do nothing;
