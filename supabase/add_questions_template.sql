-- Add questions straight from the Supabase SQL Editor. They appear on the site immediately
-- and the question count on the module card goes up by itself.
-- module_key: open Admin > Questions, pick the module, and copy its key (for example BAT107_businesscommunication).
-- correct: the letter of the right option (A, B, C or D). The site shuffles the options for every student,
-- so it does not matter which letter you use.
-- Tip: paste your PDF questions into an AI and ask it to return this exact INSERT format.

insert into public.questions (module_key, q, opt_a, opt_b, opt_c, opt_d, correct) values
('BAT107_businesscommunication', 'Which of these is a barrier to effective communication?', 'Active listening', 'Noise', 'Feedback', 'Clarity', 'B'),
('BAT107_businesscommunication', 'The person who receives a message is called the?', 'Sender', 'Channel', 'Receiver', 'Encoder', 'C');
