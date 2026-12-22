-- 拍卡记 SnapCal · Supabase 数据库结构
-- 在 Supabase 控制台 SQL Editor 中整体执行，或使用 `supabase db push`。
-- 设计要点：
--   * 每张表都开启 RLS，用户只能读写自己的数据（auth.uid()）。
--   * 先匿名登录（supabase.auth.signInAnonymously()）会立即获得真实的 auth.uid()，
--     之后通过 linkIdentity 绑定邮箱 / Apple 后 uid 不变，记录归属自动保留。
--   * meal_entries 存一餐的汇总信息，meal_items 存分项菜品（与 App 的 MealEntry / FoodItem 一一对应）。

create extension if not exists "pgcrypto";

-- ---------------------------------------------------------------------------
-- 表结构
-- ---------------------------------------------------------------------------

create table if not exists public.profiles (
  id uuid primary key references auth.users (id) on delete cascade,
  gender text not null default 'unspecified'
    check (gender in ('male', 'female', 'unspecified')),
  age integer check (age between 10 and 120),
  height_cm numeric(5, 1) check (height_cm between 80 and 250),
  weight_kg numeric(5, 1) check (weight_kg between 20 and 400),
  activity_level text not null default 'light'
    check (activity_level in ('sedentary', 'light', 'moderate', 'active', 'veryActive')),
  goal text not null default 'maintain'
    check (goal in ('lose', 'maintain', 'gain')),
  target_calories numeric(7, 1),
  target_protein numeric(6, 1),
  target_carbs numeric(6, 1),
  target_fat numeric(6, 1),
  target_is_manual boolean not null default false,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

create table if not exists public.meal_entries (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null references auth.users (id) on delete cascade,
  eaten_at timestamptz not null default now(),
  meal_type text not null check (meal_type in ('breakfast', 'lunch', 'dinner', 'snack')),
  note text not null default '',
  confidence numeric(4, 3) check (confidence >= 0 and confidence <= 1),
  health_tip text not null default '',
  source text not null default '', -- demo / gemini / openai / supabase-proxy
  image_path text, -- 可选：Supabase Storage 内的缩略图路径
  created_at timestamptz not null default now()
);

create index if not exists meal_entries_user_eaten_at_idx
  on public.meal_entries (user_id, eaten_at desc);

create table if not exists public.meal_items (
  id uuid primary key default gen_random_uuid(),
  entry_id uuid not null references public.meal_entries (id) on delete cascade,
  position integer not null default 0,
  name text not null,
  portion_grams numeric(7, 1) not null default 0 check (portion_grams >= 0),
  calories numeric(7, 1) not null default 0 check (calories >= 0),
  protein numeric(7, 1) not null default 0 check (protein >= 0),
  carbs numeric(7, 1) not null default 0 check (carbs >= 0),
  fat numeric(7, 1) not null default 0 check (fat >= 0),
  confidence numeric(4, 3) check (confidence >= 0 and confidence <= 1)
);

create index if not exists meal_items_entry_id_idx
  on public.meal_items (entry_id);

-- ---------------------------------------------------------------------------
-- RLS：行级安全策略
-- ---------------------------------------------------------------------------

alter table public.profiles enable row level security;
alter table public.meal_entries enable row level security;
alter table public.meal_items enable row level security;

-- profiles：本人可读写自己的档案
drop policy if exists "profiles_select_own" on public.profiles;
create policy "profiles_select_own" on public.profiles
  for select using (auth.uid() = id);

drop policy if exists "profiles_insert_own" on public.profiles;
create policy "profiles_insert_own" on public.profiles
  for insert with check (auth.uid() = id);

drop policy if exists "profiles_update_own" on public.profiles;
create policy "profiles_update_own" on public.profiles
  for update using (auth.uid() = id) with check (auth.uid() = id);

drop policy if exists "profiles_delete_own" on public.profiles;
create policy "profiles_delete_own" on public.profiles
  for delete using (auth.uid() = id);

-- meal_entries：本人只能读写自己的记录
drop policy if exists "meal_entries_select_own" on public.meal_entries;
create policy "meal_entries_select_own" on public.meal_entries
  for select using (auth.uid() = user_id);

drop policy if exists "meal_entries_insert_own" on public.meal_entries;
create policy "meal_entries_insert_own" on public.meal_entries
  for insert with check (auth.uid() = user_id);

drop policy if exists "meal_entries_update_own" on public.meal_entries;
create policy "meal_entries_update_own" on public.meal_entries
  for update using (auth.uid() = user_id) with check (auth.uid() = user_id);

drop policy if exists "meal_entries_delete_own" on public.meal_entries;
create policy "meal_entries_delete_own" on public.meal_entries
  for delete using (auth.uid() = user_id);

-- meal_items：通过所属 entry 的 user_id 校验归属
drop policy if exists "meal_items_select_own" on public.meal_items;
create policy "meal_items_select_own" on public.meal_items
  for select using (
    exists (
      select 1 from public.meal_entries e
      where e.id = meal_items.entry_id and e.user_id = auth.uid()
    )
  );

drop policy if exists "meal_items_insert_own" on public.meal_items;
create policy "meal_items_insert_own" on public.meal_items
  for insert with check (
    exists (
      select 1 from public.meal_entries e
      where e.id = meal_items.entry_id and e.user_id = auth.uid()
    )
  );

drop policy if exists "meal_items_update_own" on public.meal_items;
create policy "meal_items_update_own" on public.meal_items
  for update
  using (
    exists (
      select 1 from public.meal_entries e
      where e.id = meal_items.entry_id and e.user_id = auth.uid()
    )
  )
  with check (
    exists (
      select 1 from public.meal_entries e
      where e.id = meal_items.entry_id and e.user_id = auth.uid()
    )
  );

drop policy if exists "meal_items_delete_own" on public.meal_items;
create policy "meal_items_delete_own" on public.meal_items
  for delete using (
    exists (
      select 1 from public.meal_entries e
      where e.id = meal_items.entry_id and e.user_id = auth.uid()
    )
  );

-- ---------------------------------------------------------------------------
-- 触发器：新用户（含匿名登录）自动建档 + updated_at 自动更新
-- ---------------------------------------------------------------------------

create or replace function public.handle_new_user()
returns trigger
language plpgsql
security definer
set search_path = public
as $$
begin
  insert into public.profiles (id) values (new.id)
  on conflict (id) do nothing;
  return new;
end;
$$;

drop trigger if exists on_auth_user_created on auth.users;
create trigger on_auth_user_created
  after insert on auth.users
  for each row execute function public.handle_new_user();

create or replace function public.touch_updated_at()
returns trigger
language plpgsql
as $$
begin
  new.updated_at = now();
  return new;
end;
$$;

drop trigger if exists profiles_touch_updated_at on public.profiles;
create trigger profiles_touch_updated_at
  before update on public.profiles
  for each row execute function public.touch_updated_at();

-- ---------------------------------------------------------------------------
-- 说明：匿名登录转正式账号
-- ---------------------------------------------------------------------------
-- 1) App 首次启动：await supabase.auth.signInAnonymously(); 得到匿名用户（真实 auth.uid()）。
-- 2) 用户绑定邮箱 / Apple：await supabase.auth.linkIdentity(...);
--    或 updateUser(email / phone)；auth.uid() 保持不变，已有记录无需迁移。
-- 3) 若之后改为先注册再登录（非匿名），可在登录后把本地记录批量 upsert 到
--    meal_entries（user_id = auth.uid()）与 meal_items，本地优先的接口见
--    lib/services/meal_repository.dart 中的 MealRepository。
