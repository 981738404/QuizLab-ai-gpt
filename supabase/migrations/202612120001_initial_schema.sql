-- QuizLab initial schema
-- Security-first foundation: RLS is enabled and no client policies are created yet.
-- Public catalog access and all token redemption flows will be added through reviewed
-- views/RPCs or server-side Edge Functions in a later migration.

create extension if not exists pgcrypto;

create table if not exists public.quiz_categories (
  id uuid primary key default gen_random_uuid(),
  slug text not null unique,
  name text not null,
  description text,
  sort_order integer not null default 0,
  is_active boolean not null default true,
  created_at timestamptz not null default now()
);

create table if not exists public.quizzes (
  id uuid primary key default gen_random_uuid(),
  category_id uuid references public.quiz_categories(id) on delete set null,
  slug text not null unique,
  title text not null,
  subtitle text,
  description text,
  cover_url text,
  price_tokens integer not null default 0 check (price_tokens >= 0),
  access_mode text not null default 'free' check (access_mode in ('free', 'paid')),
  status text not null default 'draft' check (status in ('draft', 'published', 'archived')),
  free_preview_questions integer not null default 2 check (free_preview_questions >= 0),
  estimated_minutes integer check (estimated_minutes is null or estimated_minutes > 0),
  sort_order integer not null default 0,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  constraint quiz_access_price_consistency check (
    (access_mode = 'free' and price_tokens = 0) or
    (access_mode = 'paid' and price_tokens > 0)
  )
);

create table if not exists public.quiz_questions (
  id uuid primary key default gen_random_uuid(),
  quiz_id uuid not null references public.quizzes(id) on delete cascade,
  question_order integer not null check (question_order > 0),
  question_text text not null,
  question_type text not null default 'single_choice'
    check (question_type in ('single_choice', 'multiple_choice', 'scale', 'text')),
  options jsonb not null default '[]'::jsonb,
  scoring jsonb not null default '{}'::jsonb,
  is_active boolean not null default true,
  created_at timestamptz not null default now(),
  unique (quiz_id, question_order)
);

-- User profile records are linked to Supabase Auth identities.
create table if not exists public.user_profiles (
  user_id uuid primary key references auth.users(id) on delete cascade,
  display_name text,
  avatar_url text,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

-- Wallet balances are maintained by trusted server-side logic only.
create table if not exists public.token_wallets (
  user_id uuid primary key references auth.users(id) on delete cascade,
  balance integer not null default 0 check (balance >= 0),
  updated_at timestamptz not null default now()
);

-- Store only a cryptographic hash of a redeemable token, never the raw token.
create table if not exists public.token_codes (
  id uuid primary key default gen_random_uuid(),
  token_hash text not null unique,
  token_mode text not null check (token_mode in ('wallet', 'single_use')),
  face_value integer not null check (face_value > 0),
  remaining_value integer not null check (remaining_value >= 0),
  status text not null default 'active'
    check (status in ('active', 'redeemed', 'frozen', 'expired')),
  expires_at timestamptz,
  created_by uuid references auth.users(id) on delete set null,
  created_at timestamptz not null default now(),
  check (remaining_value <= face_value),
  check (token_mode <> 'single_use' or remaining_value in (0, face_value))
);

create table if not exists public.token_transactions (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null references auth.users(id) on delete cascade,
  token_code_id uuid references public.token_codes(id) on delete set null,
  transaction_type text not null
    check (transaction_type in ('token_redeem', 'quiz_purchase', 'admin_adjustment', 'refund')),
  amount integer not null check (amount <> 0),
  balance_after integer check (balance_after is null or balance_after >= 0),
  idempotency_key text unique,
  note text,
  created_at timestamptz not null default now()
);

create table if not exists public.quiz_entitlements (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null references auth.users(id) on delete cascade,
  quiz_id uuid not null references public.quizzes(id) on delete restrict,
  token_transaction_id uuid references public.token_transactions(id) on delete set null,
  access_type text not null check (access_type in ('free', 'paid', 'admin')),
  granted_at timestamptz not null default now(),
  unique (user_id, quiz_id)
);

create table if not exists public.quiz_attempts (
  id uuid primary key default gen_random_uuid(),
  user_id uuid references auth.users(id) on delete set null,
  quiz_id uuid not null references public.quizzes(id) on delete restrict,
  status text not null default 'in_progress'
    check (status in ('in_progress', 'submitted', 'completed', 'abandoned')),
  started_at timestamptz not null default now(),
  submitted_at timestamptz,
  result_payload jsonb,
  share_code text unique
);

create table if not exists public.quiz_attempt_answers (
  id uuid primary key default gen_random_uuid(),
  attempt_id uuid not null references public.quiz_attempts(id) on delete cascade,
  question_id uuid not null references public.quiz_questions(id) on delete restrict,
  answer_payload jsonb not null,
  answered_at timestamptz not null default now(),
  unique (attempt_id, question_id)
);

create table if not exists public.admin_memberships (
  user_id uuid primary key references auth.users(id) on delete cascade,
  role text not null check (role in ('super_admin', 'admin', 'operator')),
  created_at timestamptz not null default now()
);

create index if not exists idx_quizzes_category_status
  on public.quizzes(category_id, status, sort_order);
create index if not exists idx_questions_quiz_order
  on public.quiz_questions(quiz_id, question_order);
create index if not exists idx_token_transactions_user_created
  on public.token_transactions(user_id, created_at desc);
create index if not exists idx_quiz_attempts_user_created
  on public.quiz_attempts(user_id, started_at desc);
create index if not exists idx_quiz_attempts_share_code
  on public.quiz_attempts(share_code);

-- Enable RLS on every application table. No anon/authenticated policies are
-- intentionally added in this foundation migration; client access remains denied.
alter table public.quiz_categories enable row level security;
alter table public.quizzes enable row level security;
alter table public.quiz_questions enable row level security;
alter table public.user_profiles enable row level security;
alter table public.token_wallets enable row level security;
alter table public.token_codes enable row level security;
alter table public.token_transactions enable row level security;
alter table public.quiz_entitlements enable row level security;
alter table public.quiz_attempts enable row level security;
alter table public.quiz_attempt_answers enable row level security;
alter table public.admin_memberships enable row level security;
