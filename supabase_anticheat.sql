-- ============================================================
-- DEX V2 — ANTI-CHEAT NO SERVIDOR (Supabase / PostgreSQL)
-- Gerado em 19/12/2026 a partir dos dados reais do cliente.
--
-- COMO INSTALAR: Supabase Dashboard > SQL Editor > cole este
-- arquivo inteiro > Run. Pode rodar de novo sem duplicar nada
-- (tudo é "if not exists" / "or replace" / upsert).
--
-- O QUE MUDA:
--   * O estado do jogo (saldo, cartas, cópias, níveis, XP) passa
--     a morar em public.dex_estado, uma tabela que o cliente NÃO
--     consegue ler nem escrever direto (RLS sem policy + revoke).
--   * Comprar booster, upgrade, evoluir, coletar renda e mudar
--     nick viram funções RPC SECURITY DEFINER que validam tudo
--     no servidor: preço, saldo, sorteio, promoção, XP e prêmio.
--     Editar o localStorage ou o save antigo não cria moeda nem
--     carta — o servidor ignora o que o cliente afirma ter.
--   * As trocas continuam nas RPCs que já existiam; o estado
--     reconcilia as quantidades de colecao_cartas a cada leitura
--     (dex_colecao_esperada guarda o último valor conhecido, a
--     diferença é o que entrou/saiu por troca).
--   * Saves existentes em jogador_saves são migrados uma vez
--     (bloco no fim). Depois de testar, rode também o arquivo
--     supabase_anticheat_trancar.sql para fechar a escrita
--     direta nas tabelas antigas.
--
-- PRÉ-REQUISITOS (já existem no seu projeto): auth.users,
-- public.jogador_saves e public.colecao_cartas(user_id,
-- carta_numero, quantidade) — as mesmas que o sistema de
-- trocas usa hoje.
-- ============================================================

-- ---------------- tabelas de configuração (só o servidor lê) ----------------

create table if not exists public.dex_raridades (
    id text primary key,
    ordem int not null,
    preco int not null,               -- preço fixo do booster (média da faixa antiga)
    renda_min numeric not null,
    renda_max numeric not null,
    promove_para text,
    multiplicador_custo numeric not null,
    chance_promover_max numeric not null,
    custo_evolucao int[] not null
);

create table if not exists public.dex_colecoes (
    colecao int primary key,          -- 0..4, mesma ordem de EXPANSOES no cliente
    tier_base text not null,
    numero_min int not null,
    numero_max int not null
);

create table if not exists public.dex_catalogo (
    numero int primary key,
    raridade text not null,
    tipo text not null,
    colecao int not null,
    taxa numeric not null,            -- moedas/s fixa da carta (nível 1)
    destaque boolean not null default false
);

-- ---------------- estado autoritativo do jogador ----------------

create table if not exists public.dex_estado (
    user_id uuid primary key references auth.users(id) on delete cascade,
    saldo numeric not null default 2500 check (saldo >= 0),
    niveis jsonb not null default '{"comum": 1}'::jsonb,
    possuidas int[] not null default '{}',
    deck int[] not null default '{}',
    copias jsonb not null default '{}'::jsonb,
    niveis_cartas jsonb not null default '{}'::jsonb,
    conta jsonb not null default '{"nivel": 1, "xp": 0}'::jsonb,
    identidade jsonb not null default '{}'::jsonb,
    mudancas_nick_restantes int not null default 2,
    ultimo_coleta timestamptz not null default now(),
    criado_em timestamptz not null default now(),
    atualizado_em timestamptz not null default now()
);

-- último valor conhecido de colecao_cartas por carta: a diferença
-- para o valor atual é o que uma troca moveu desde a última leitura
create table if not exists public.dex_colecao_esperada (
    user_id uuid not null references auth.users(id) on delete cascade,
    carta_numero int not null,
    quantidade int not null,
    primary key (user_id, carta_numero)
);

alter table public.dex_raridades enable row level security;
alter table public.dex_colecoes enable row level security;
alter table public.dex_catalogo enable row level security;
alter table public.dex_estado enable row level security;
alter table public.dex_colecao_esperada enable row level security;

-- nenhuma policy = ninguém lê/escreve direto; só as funções
-- SECURITY DEFINER abaixo (que rodam como dono das tabelas)
revoke all on public.dex_raridades, public.dex_colecoes, public.dex_catalogo,
              public.dex_estado, public.dex_colecao_esperada
    from public, anon, authenticated;

-- ---------------- dados de configuração ----------------

insert into public.dex_raridades
    (id, ordem, preco, renda_min, renda_max, promove_para,
     multiplicador_custo, chance_promover_max, custo_evolucao)
values
    ('comum', 1, 400, 0.6, 1.0, 'incomum', 1, 40, array[10,20,40,80]),
    ('incomum', 2, 2000, 1.2, 2.2, 'rara', 5, 30, array[8,16,30,55]),
    ('rara', 3, 15000, 3, 6, 'rara-dupla', 20, 20, array[5,10,18,32]),
    ('rara-dupla', 4, 45000, 7, 12, 'ilustracao-rara', 60, 15, array[4,8,14,24]),
    ('ilustracao-rara', 5, 120000, 14, 25, 'rara-ultra', 150, 12, array[3,6,11,18]),
    ('rara-ultra', 6, 275000, 28, 50, 'ilustracao-rara-especial', 400, 10, array[3,5,8,13]),
    ('ilustracao-rara-especial', 7, 525000, 55, 80, 'rara-mega-ataque', 1000, 8, array[2,4,6,10]),
    ('rara-mega-ataque', 8, 775000, 85, 105, 'mega-hiper-rara', 2200, 5, array[2,3,4,7]),
    ('mega-hiper-rara', 9, 950000, 110, 130, null, 4500, 0, array[1,2,3,4])
on conflict (id) do update set
    ordem = excluded.ordem, preco = excluded.preco,
    renda_min = excluded.renda_min, renda_max = excluded.renda_max,
    promove_para = excluded.promove_para,
    multiplicador_custo = excluded.multiplicador_custo,
    chance_promover_max = excluded.chance_promover_max,
    custo_evolucao = excluded.custo_evolucao;

insert into public.dex_colecoes (colecao, tier_base, numero_min, numero_max)
values
    (0, 'comum', 1, 120),
    (1, 'incomum', 121, 242),
    (2, 'rara', 243, 366),
    (3, 'rara-dupla', 367, 661),
    (4, 'ilustracao-rara', 662, 791)
on conflict (colecao) do update set
    tier_base = excluded.tier_base,
    numero_min = excluded.numero_min, numero_max = excluded.numero_max;

insert into public.dex_catalogo (numero, raridade, tipo, colecao, taxa, destaque)
values
    (1, 'comum', 'Grama', 0, 0.86, false),
    (2, 'comum', 'Grama', 0, 0.66, false),
    (3, 'comum', 'Grama', 0, 0.78, false),
    (4, 'rara-dupla', 'Grama', 0, 10.90, false),
    (5, 'comum', 'Grama', 0, 0.83, false),
    (6, 'incomum', 'Grama', 0, 2.06, false),
    (7, 'incomum', 'Fogo', 0, 1.22, false),
    (8, 'rara-dupla', 'Fogo', 0, 10.58, false),
    (9, 'comum', 'Fogo', 0, 0.90, false),
    (10, 'comum', 'Fogo', 0, 0.99, false),
    (11, 'comum', 'Fogo', 0, 0.91, false),
    (12, 'rara', 'Fogo', 0, 5.39, false),
    (13, 'comum', 'Água', 0, 0.87, false),
    (14, 'incomum', 'Água', 0, 2.00, false),
    (15, 'comum', 'Água', 0, 0.68, false),
    (16, 'rara-dupla', 'Água', 0, 11.28, false),
    (17, 'incomum', 'Água', 0, 1.86, false),
    (18, 'comum', 'Água', 0, 0.96, false),
    (19, 'comum', 'Água', 0, 0.99, false),
    (20, 'rara', 'Água', 0, 3.51, false),
    (21, 'comum', 'Água', 0, 0.92, false),
    (22, 'incomum', 'Água', 0, 1.28, false),
    (23, 'comum', 'Raios', 0, 0.86, false),
    (24, 'incomum', 'Raios', 0, 1.43, false),
    (25, 'comum', 'Raios', 0, 0.66, false),
    (26, 'incomum', 'Raios', 0, 1.95, false),
    (27, 'rara-dupla', 'Raios', 0, 11.45, true),
    (28, 'rara', 'Raios', 0, 3.33, false),
    (29, 'comum', 'Psíquico', 0, 0.71, false),
    (30, 'incomum', 'Psíquico', 0, 1.58, false),
    (31, 'rara-dupla', 'Psíquico', 0, 9.07, false),
    (32, 'comum', 'Psíquico', 0, 0.64, false),
    (33, 'comum', 'Psíquico', 0, 0.99, false),
    (34, 'incomum', 'Psíquico', 0, 1.52, false),
    (35, 'rara', 'Psíquico', 0, 4.27, false),
    (36, 'comum', 'Psíquico', 0, 0.63, false),
    (37, 'incomum', 'Psíquico', 0, 2.04, false),
    (38, 'rara-dupla', 'Psíquico', 0, 9.18, true),
    (39, 'incomum', 'Psíquico', 0, 1.88, false),
    (40, 'incomum', 'Psíquico', 0, 1.98, false),
    (41, 'incomum', 'Psíquico', 0, 2.04, false),
    (42, 'comum', 'Lutador', 0, 0.71, false),
    (43, 'comum', 'Lutador', 0, 0.64, false),
    (44, 'comum', 'Lutador', 0, 0.83, false),
    (45, 'rara-dupla', 'Lutador', 0, 8.27, false),
    (46, 'comum', 'Lutador', 0, 1.00, false),
    (47, 'rara', 'Lutador', 0, 4.62, false),
    (48, 'rara-dupla', 'Escuridão', 0, 11.51, true),
    (49, 'comum', 'Escuridão', 0, 0.93, false),
    (50, 'comum', 'Escuridão', 0, 0.60, false),
    (51, 'comum', 'Escuridão', 0, 0.88, false),
    (52, 'incomum', 'Escuridão', 0, 1.60, false),
    (53, 'comum', 'Escuridão', 0, 0.88, false),
    (54, 'incomum', 'Escuridão', 0, 1.31, false),
    (55, 'rara-dupla', 'Escuridão', 0, 8.20, false),
    (56, 'rara', 'Escuridão', 0, 5.51, false),
    (57, 'comum', 'Escuridão', 0, 0.72, false),
    (58, 'comum', 'Escuridão', 0, 0.92, false),
    (59, 'rara', 'Escuridão', 0, 5.18, false),
    (60, 'comum', 'Metal', 0, 0.82, false),
    (61, 'comum', 'Metal', 0, 0.70, false),
    (62, 'rara', 'Metal', 0, 4.17, false),
    (63, 'comum', 'Metal', 0, 0.85, false),
    (64, 'incomum', 'Metal', 0, 1.26, false),
    (65, 'rara-dupla', 'Metal', 0, 8.56, true),
    (66, 'comum', 'Normal', 0, 0.88, false),
    (67, 'comum', 'Normal', 0, 0.83, false),
    (68, 'incomum', 'Normal', 0, 1.99, false),
    (69, 'comum', 'Normal', 0, 0.65, false),
    (70, 'rara', 'Normal', 0, 4.44, false),
    (71, 'comum', 'Normal', 0, 0.66, false),
    (72, 'comum', 'Treinador', 0, 0.98, false),
    (73, 'comum', 'Treinador', 0, 0.82, false),
    (74, 'incomum', 'Treinador', 0, 1.48, false),
    (75, 'incomum', 'Treinador', 0, 1.80, false),
    (76, 'incomum', 'Treinador', 0, 1.57, false),
    (77, 'incomum', 'Treinador', 0, 1.98, false),
    (78, 'incomum', 'Treinador', 0, 1.72, false),
    (79, 'incomum', 'Treinador', 0, 1.99, false),
    (80, 'incomum', 'Treinador', 0, 2.04, false),
    (81, 'incomum', 'Treinador', 0, 2.19, false),
    (82, 'incomum', 'Treinador', 0, 1.20, false),
    (83, 'rara', 'Treinador', 0, 4.18, false),
    (84, 'rara', 'Treinador', 0, 3.64, false),
    (85, 'ilustracao-rara', 'Grama', 0, 21.10, false),
    (86, 'ilustracao-rara', 'Fogo', 0, 14.73, false),
    (87, 'ilustracao-rara', 'Água', 0, 18.75, false),
    (88, 'ilustracao-rara', 'Água', 0, 18.95, false),
    (89, 'ilustracao-rara', 'Raios', 0, 23.03, false),
    (90, 'ilustracao-rara', 'Psíquico', 0, 16.65, false),
    (91, 'ilustracao-rara', 'Psíquico', 0, 19.63, false),
    (92, 'ilustracao-rara', 'Escuridão', 0, 22.41, false),
    (93, 'ilustracao-rara', 'Metal', 0, 17.17, false),
    (94, 'ilustracao-rara', 'Normal', 0, 15.10, false),
    (95, 'ilustracao-rara', 'Normal', 0, 24.42, false),
    (96, 'rara-ultra', 'Grama', 0, 49.84, false),
    (97, 'rara-ultra', 'Água', 0, 41.12, false),
    (98, 'rara-ultra', 'Raios', 0, 49.70, false),
    (99, 'rara-ultra', 'Psíquico', 0, 34.30, false),
    (100, 'rara-ultra', 'Lutador', 0, 32.14, false),
    (101, 'rara-ultra', 'Escuridão', 0, 38.89, false),
    (102, 'rara-ultra', 'Escuridão', 0, 30.08, false),
    (103, 'rara-ultra', 'Metal', 0, 49.48, false),
    (104, 'rara-ultra', 'Treinador', 0, 38.27, false),
    (105, 'rara-ultra', 'Treinador', 0, 35.48, false),
    (106, 'rara-ultra', 'Treinador', 0, 34.14, false),
    (107, 'rara-ultra', 'Treinador', 0, 41.31, false),
    (108, 'rara-ultra', 'Treinador', 0, 32.21, false),
    (109, 'rara-ultra', 'Treinador', 0, 30.40, false),
    (110, 'rara-ultra', 'Treinador', 0, 38.33, false),
    (111, 'rara-ultra', 'Treinador', 0, 45.90, false),
    (112, 'rara-ultra', 'Treinador', 0, 36.60, false),
    (113, 'rara-ultra', 'Treinador', 0, 33.86, false),
    (114, 'ilustracao-rara-especial', 'Raios', 0, 65.37, false),
    (115, 'ilustracao-rara-especial', 'Psíquico', 0, 61.83, false),
    (116, 'ilustracao-rara-especial', 'Escuridão', 0, 68.88, false),
    (117, 'ilustracao-rara-especial', 'Escuridão', 0, 64.76, false),
    (118, 'ilustracao-rara-especial', 'Treinador', 0, 59.22, false),
    (119, 'ilustracao-rara-especial', 'Treinador', 0, 62.86, false),
    (120, 'mega-hiper-rara', 'Escuridão', 0, 117.10, true),
    (121, 'comum', 'Grama', 1, 0.73, false),
    (122, 'comum', 'Grama', 1, 0.96, false),
    (123, 'rara-dupla', 'Grama', 1, 11.46, false),
    (124, 'comum', 'Grama', 1, 0.60, false),
    (125, 'comum', 'Grama', 1, 0.74, false),
    (126, 'comum', 'Grama', 1, 0.75, false),
    (127, 'rara', 'Grama', 1, 5.40, false),
    (128, 'comum', 'Fogo', 1, 0.90, false),
    (129, 'incomum', 'Fogo', 1, 1.40, false),
    (130, 'rara', 'Fogo', 1, 5.11, false),
    (131, 'comum', 'Fogo', 1, 0.94, false),
    (132, 'comum', 'Fogo', 1, 0.99, false),
    (133, 'rara', 'Fogo', 1, 4.56, false),
    (134, 'comum', 'Fogo', 1, 0.74, false),
    (135, 'rara-dupla', 'Fogo', 1, 8.33, true),
    (136, 'comum', 'Água', 1, 0.88, false),
    (137, 'comum', 'Água', 1, 0.95, false),
    (138, 'incomum', 'Água', 1, 1.88, false),
    (139, 'rara', 'Água', 1, 4.61, false),
    (140, 'comum', 'Água', 1, 0.76, false),
    (141, 'comum', 'Água', 1, 0.69, false),
    (142, 'rara-dupla', 'Água', 1, 11.78, true),
    (143, 'comum', 'Água', 1, 0.64, false),
    (144, 'incomum', 'Água', 1, 1.33, false),
    (145, 'comum', 'Grama', 1, 0.83, false),
    (146, 'incomum', 'Grama', 1, 1.97, false),
    (147, 'comum', 'Raios', 1, 0.81, false),
    (148, 'comum', 'Raios', 1, 0.90, false),
    (149, 'rara', 'Raios', 1, 3.95, false),
    (150, 'comum', 'Raios', 1, 0.84, false),
    (151, 'incomum', 'Psíquico', 1, 1.99, false),
    (152, 'incomum', 'Psíquico', 1, 1.88, false),
    (153, 'incomum', 'Psíquico', 1, 1.52, false),
    (154, 'incomum', 'Psíquico', 1, 1.80, false),
    (155, 'rara-dupla', 'Psíquico', 1, 10.12, true),
    (156, 'comum', 'Psíquico', 1, 0.95, false),
    (157, 'incomum', 'Psíquico', 1, 2.08, false),
    (158, 'comum', 'Grama', 1, 0.90, false),
    (159, 'rara', 'Grama', 1, 4.99, false),
    (160, 'comum', 'Grama', 1, 0.75, false),
    (161, 'rara-dupla', 'Grama', 1, 8.98, false),
    (162, 'rara', 'Psíquico', 1, 4.06, false),
    (163, 'incomum', 'Lutador', 1, 2.11, false),
    (164, 'comum', 'Lutador', 1, 0.98, false),
    (165, 'comum', 'Lutador', 1, 0.85, false),
    (166, 'comum', 'Psíquico', 1, 0.66, false),
    (167, 'incomum', 'Psíquico', 1, 1.89, false),
    (168, 'rara-dupla', 'Lutador', 1, 9.16, false),
    (169, 'comum', 'Psíquico', 1, 0.70, false),
    (170, 'comum', 'Psíquico', 1, 0.90, false),
    (171, 'rara', 'Psíquico', 1, 4.43, false),
    (172, 'comum', 'Água', 1, 0.92, false),
    (173, 'comum', 'Escuridão', 1, 0.70, false),
    (174, 'incomum', 'Escuridão', 1, 1.57, false),
    (175, 'rara-dupla', 'Escuridão', 1, 10.75, false),
    (176, 'comum', 'Psíquico', 1, 0.77, false),
    (177, 'incomum', 'Psíquico', 1, 1.76, false),
    (178, 'comum', 'Água', 1, 0.92, false),
    (179, 'comum', 'Metal', 1, 0.88, false),
    (180, 'comum', 'Metal', 1, 0.97, false),
    (181, 'incomum', 'Metal', 1, 1.56, false),
    (182, 'comum', 'Grama', 1, 0.69, false),
    (183, 'incomum', 'Grama', 1, 1.44, false),
    (184, 'rara-dupla', 'Metal', 1, 11.79, false),
    (185, 'rara-dupla', 'Dragão', 1, 10.86, true),
    (186, 'comum', 'Dragão', 1, 0.66, false),
    (187, 'comum', 'Dragão', 1, 0.63, false),
    (188, 'rara', 'Dragão', 1, 3.64, false),
    (189, 'incomum', 'Normal', 1, 1.44, false),
    (190, 'comum', 'Normal', 1, 0.63, false),
    (191, 'comum', 'Normal', 1, 0.92, false),
    (192, 'comum', 'Normal', 1, 0.83, false),
    (193, 'rara-dupla', 'Normal', 1, 11.50, false),
    (194, 'incomum', 'Treinador', 1, 1.70, false),
    (195, 'incomum', 'Treinador', 1, 1.99, false),
    (196, 'incomum', 'Treinador', 1, 2.05, false),
    (197, 'incomum', 'Treinador', 1, 1.20, false),
    (198, 'incomum', 'Treinador', 1, 1.49, false),
    (199, 'incomum', 'Treinador', 1, 1.80, false),
    (200, 'incomum', 'Treinador', 1, 1.37, false),
    (201, 'incomum', 'Treinador', 1, 2.03, false),
    (202, 'incomum', 'Treinador', 1, 1.82, false),
    (203, 'incomum', 'Treinador', 1, 1.60, false),
    (204, 'rara', 'Treinador', 1, 3.43, false),
    (205, 'rara', 'Treinador', 1, 4.45, false),
    (206, 'rara', 'Treinador', 1, 5.42, false),
    (207, 'ilustracao-rara', 'Grama', 1, 21.13, false),
    (208, 'ilustracao-rara', 'Água', 1, 15.24, false),
    (209, 'ilustracao-rara', 'Água', 1, 21.78, false),
    (210, 'ilustracao-rara', 'Raios', 1, 15.88, false),
    (211, 'ilustracao-rara', 'Psíquico', 1, 17.13, false),
    (212, 'ilustracao-rara', 'Psíquico', 1, 19.60, false),
    (213, 'ilustracao-rara', 'Psíquico', 1, 20.09, false),
    (214, 'ilustracao-rara', 'Metal', 1, 16.59, false),
    (215, 'ilustracao-rara', 'Dragão', 1, 15.93, false),
    (216, 'ilustracao-rara', 'Normal', 1, 17.89, false),
    (217, 'ilustracao-rara', 'Normal', 1, 15.11, false),
    (218, 'rara-ultra', 'Grama', 1, 48.61, false),
    (219, 'rara-ultra', 'Fogo', 1, 40.31, false),
    (220, 'rara-ultra', 'Água', 1, 42.39, false),
    (221, 'rara-ultra', 'Psíquico', 1, 32.14, false),
    (222, 'rara-ultra', 'Grama', 1, 32.67, false),
    (223, 'rara-ultra', 'Metal', 1, 46.51, false),
    (224, 'rara-ultra', 'Dragão', 1, 32.18, false),
    (225, 'rara-ultra', 'Normal', 1, 36.14, false),
    (226, 'rara-ultra', 'Treinador', 1, 33.09, false),
    (227, 'rara-ultra', 'Treinador', 1, 47.45, false),
    (228, 'rara-ultra', 'Treinador', 1, 39.21, false),
    (229, 'rara-ultra', 'Treinador', 1, 31.62, false),
    (230, 'rara-ultra', 'Treinador', 1, 49.28, false),
    (231, 'rara-ultra', 'Treinador', 1, 29.21, false),
    (232, 'rara-ultra', 'Treinador', 1, 36.71, false),
    (233, 'rara-ultra', 'Treinador', 1, 39.12, false),
    (234, 'rara-ultra', 'Treinador', 1, 32.99, false),
    (235, 'rara-ultra', 'Treinador', 1, 48.03, false),
    (236, 'ilustracao-rara-especial', 'Água', 1, 64.33, false),
    (237, 'ilustracao-rara-especial', 'Psíquico', 1, 58.11, false),
    (238, 'ilustracao-rara-especial', 'Dragão', 1, 56.77, false),
    (239, 'ilustracao-rara-especial', 'Normal', 1, 72.69, false),
    (240, 'ilustracao-rara-especial', 'Treinador', 1, 69.66, false),
    (241, 'ilustracao-rara-especial', 'Treinador', 1, 73.52, false),
    (242, 'mega-hiper-rara', 'Água', 1, 114.75, true),
    (243, 'comum', 'Grama', 2, 0.76, false),
    (244, 'comum', 'Grama', 2, 0.78, false),
    (245, 'incomum', 'Grama', 2, 1.90, false),
    (246, 'comum', 'Grama', 2, 0.75, false),
    (247, 'comum', 'Grama', 2, 0.84, false),
    (248, 'rara', 'Grama', 2, 4.39, false),
    (249, 'comum', 'Grama', 2, 0.62, false),
    (250, 'comum', 'Grama', 2, 0.63, false),
    (251, 'incomum', 'Grama', 2, 2.01, false),
    (252, 'comum', 'Grama', 2, 1.00, false),
    (253, 'comum', 'Grama', 2, 0.94, false),
    (254, 'rara-dupla', 'Grama', 2, 8.13, false),
    (255, 'comum', 'Fogo', 2, 0.99, false),
    (256, 'incomum', 'Fogo', 2, 1.69, false),
    (257, 'comum', 'Fogo', 2, 0.79, false),
    (258, 'rara-dupla', 'Fogo', 2, 8.11, false),
    (259, 'incomum', 'Fogo', 2, 2.16, false),
    (260, 'comum', 'Água', 2, 0.66, false),
    (261, 'rara', 'Água', 2, 4.32, false),
    (262, 'comum', 'Água', 2, 0.79, false),
    (263, 'rara-dupla', 'Água', 2, 7.70, true),
    (264, 'rara-dupla', 'Água', 2, 8.52, false),
    (265, 'comum', 'Água', 2, 0.81, false),
    (266, 'rara', 'Água', 2, 3.50, false),
    (267, 'incomum', 'Fogo', 2, 1.37, false),
    (268, 'comum', 'Raios', 2, 0.66, false),
    (269, 'incomum', 'Raios', 2, 1.51, false),
    (270, 'rara', 'Raios', 2, 3.69, false),
    (271, 'comum', 'Raios', 2, 0.82, false),
    (272, 'comum', 'Psíquico', 2, 0.61, false),
    (273, 'rara-dupla', 'Psíquico', 2, 9.04, true),
    (274, 'comum', 'Metal', 2, 0.89, false),
    (275, 'comum', 'Psíquico', 2, 0.89, false),
    (276, 'incomum', 'Psíquico', 2, 1.94, false),
    (277, 'comum', 'Psíquico', 2, 0.96, false),
    (278, 'incomum', 'Psíquico', 2, 2.18, false),
    (279, 'comum', 'Lutador', 2, 0.88, false),
    (280, 'comum', 'Lutador', 2, 0.60, false),
    (281, 'comum', 'Lutador', 2, 0.75, false),
    (282, 'incomum', 'Lutador', 2, 1.66, false),
    (283, 'rara', 'Lutador', 2, 3.20, false),
    (284, 'comum', 'Lutador', 2, 0.86, false),
    (285, 'incomum', 'Lutador', 2, 1.20, false),
    (286, 'comum', 'Lutador', 2, 0.76, false),
    (287, 'rara', 'Lutador', 2, 5.90, false),
    (288, 'comum', 'Lutador', 2, 0.93, false),
    (289, 'rara-dupla', 'Lutador', 2, 9.17, true),
    (290, 'comum', 'Psíquico', 2, 0.73, false),
    (291, 'comum', 'Psíquico', 2, 0.73, false),
    (292, 'rara', 'Psíquico', 2, 5.74, false),
    (293, 'comum', 'Escuridão', 2, 0.73, false),
    (294, 'incomum', 'Escuridão', 2, 1.67, false),
    (295, 'rara-dupla', 'Escuridão', 2, 10.88, false),
    (296, 'rara', 'Escuridão', 2, 5.75, false),
    (297, 'rara-dupla', 'Metal', 2, 7.72, false),
    (298, 'comum', 'Metal', 2, 0.79, false),
    (299, 'comum', 'Metal', 2, 0.72, false),
    (300, 'incomum', 'Metal', 2, 1.60, false),
    (301, 'comum', 'Metal', 2, 0.74, false),
    (302, 'comum', 'Normal', 2, 0.73, false),
    (303, 'incomum', 'Normal', 2, 1.29, false),
    (304, 'rara-dupla', 'Normal', 2, 11.46, true),
    (305, 'comum', 'Normal', 2, 0.79, false),
    (306, 'comum', 'Normal', 2, 0.77, false),
    (307, 'incomum', 'Normal', 2, 1.85, false),
    (308, 'comum', 'Normal', 2, 0.69, false),
    (309, 'comum', 'Normal', 2, 0.80, false),
    (310, 'comum', 'Treinador', 2, 0.73, false),
    (311, 'comum', 'Treinador', 2, 0.61, false),
    (312, 'incomum', 'Treinador', 2, 1.66, false),
    (313, 'comum', 'Treinador', 2, 0.99, false),
    (314, 'comum', 'Treinador', 2, 0.77, false),
    (315, 'incomum', 'Treinador', 2, 2.14, false),
    (316, 'comum', 'Treinador', 2, 0.75, false),
    (317, 'incomum', 'Treinador', 2, 1.87, false),
    (318, 'incomum', 'Treinador', 2, 2.15, false),
    (319, 'incomum', 'Treinador', 2, 1.26, false),
    (320, 'incomum', 'Treinador', 2, 1.33, false),
    (321, 'incomum', 'Treinador', 2, 1.94, false),
    (322, 'comum', 'Treinador', 2, 0.74, false),
    (323, 'incomum', 'Treinador', 2, 1.85, false),
    (324, 'comum', 'Treinador', 2, 0.85, false),
    (325, 'comum', 'Treinador', 2, 0.89, false),
    (326, 'incomum', 'Treinador', 2, 1.35, false),
    (327, 'incomum', 'Treinador', 2, 1.35, false),
    (328, 'rara', 'Energia', 2, 4.27, false),
    (329, 'rara', 'Energia', 2, 5.82, false),
    (330, 'rara', 'Energia', 2, 4.19, false),
    (331, 'ilustracao-rara', 'Grama', 2, 23.50, false),
    (332, 'ilustracao-rara', 'Grama', 2, 21.74, false),
    (333, 'ilustracao-rara', 'Fogo', 2, 17.60, false),
    (334, 'ilustracao-rara', 'Água', 2, 16.53, false),
    (335, 'ilustracao-rara', 'Raios', 2, 23.29, false),
    (336, 'ilustracao-rara', 'Psíquico', 2, 24.94, false),
    (337, 'ilustracao-rara', 'Psíquico', 2, 16.08, false),
    (338, 'ilustracao-rara', 'Lutador', 2, 24.50, false),
    (339, 'ilustracao-rara', 'Escuridão', 2, 15.96, false),
    (340, 'ilustracao-rara', 'Metal', 2, 23.87, false),
    (341, 'ilustracao-rara', 'Normal', 2, 21.29, false),
    (342, 'rara-ultra', 'Grama', 2, 49.21, false),
    (343, 'rara-ultra', 'Fogo', 2, 47.26, false),
    (344, 'rara-ultra', 'Água', 2, 38.75, false),
    (345, 'rara-ultra', 'Psíquico', 2, 30.42, false),
    (346, 'rara-ultra', 'Lutador', 2, 44.26, false),
    (347, 'rara-ultra', 'Escuridão', 2, 40.63, false),
    (348, 'rara-ultra', 'Metal', 2, 30.67, false),
    (349, 'rara-ultra', 'Normal', 2, 43.41, false),
    (350, 'rara-ultra', 'Treinador', 2, 37.45, false),
    (351, 'rara-ultra', 'Treinador', 2, 35.08, false),
    (352, 'rara-ultra', 'Treinador', 2, 28.60, false),
    (353, 'rara-ultra', 'Treinador', 2, 30.00, false),
    (354, 'rara-ultra', 'Treinador', 2, 40.13, false),
    (355, 'rara-ultra', 'Treinador', 2, 49.12, false),
    (356, 'rara-ultra', 'Treinador', 2, 31.60, false),
    (357, 'rara-ultra', 'Treinador', 2, 39.69, false),
    (358, 'rara-ultra', 'Treinador', 2, 42.89, false),
    (359, 'rara-ultra', 'Treinador', 2, 34.06, false),
    (360, 'ilustracao-rara-especial', 'Água', 2, 72.69, false),
    (361, 'ilustracao-rara-especial', 'Psíquico', 2, 67.93, false),
    (362, 'ilustracao-rara-especial', 'Lutador', 2, 72.04, false),
    (363, 'ilustracao-rara-especial', 'Normal', 2, 66.21, false),
    (364, 'ilustracao-rara-especial', 'Treinador', 2, 55.58, false),
    (365, 'ilustracao-rara-especial', 'Treinador', 2, 79.17, false),
    (366, 'mega-hiper-rara', 'Lutador', 2, 111.50, true),
    (367, 'comum', 'Grama', 3, 0.76, false),
    (368, 'incomum', 'Grama', 3, 1.39, false),
    (369, 'rara-dupla', 'Grama', 3, 7.91, false),
    (370, 'comum', 'Grama', 3, 0.81, false),
    (371, 'incomum', 'Grama', 3, 2.13, false),
    (372, 'rara', 'Grama', 3, 4.43, false),
    (373, 'comum', 'Grama', 3, 0.83, false),
    (374, 'comum', 'Grama', 3, 0.93, false),
    (375, 'incomum', 'Grama', 3, 1.53, false),
    (376, 'rara-dupla', 'Grama', 3, 9.24, false),
    (377, 'comum', 'Grama', 3, 0.76, false),
    (378, 'comum', 'Grama', 3, 0.68, false),
    (379, 'incomum', 'Grama', 3, 1.90, false),
    (380, 'comum', 'Grama', 3, 0.86, false),
    (381, 'incomum', 'Grama', 3, 2.06, false),
    (382, 'comum', 'Grama', 3, 0.62, false),
    (383, 'comum', 'Grama', 3, 0.85, false),
    (384, 'comum', 'Grama', 3, 0.70, false),
    (385, 'rara', 'Grama', 3, 5.30, false),
    (386, 'comum', 'Fogo', 3, 0.84, false),
    (387, 'incomum', 'Fogo', 3, 1.75, false),
    (388, 'rara-dupla', 'Fogo', 3, 10.31, true),
    (389, 'comum', 'Fogo', 3, 0.82, false),
    (390, 'rara', 'Fogo', 3, 4.15, false),
    (391, 'rara', 'Fogo', 3, 4.64, false),
    (392, 'rara-dupla', 'Fogo', 3, 11.04, false),
    (393, 'comum', 'Fogo', 3, 0.81, false),
    (394, 'incomum', 'Fogo', 3, 1.98, false),
    (395, 'comum', 'Fogo', 3, 0.75, false),
    (396, 'incomum', 'Fogo', 3, 2.13, false),
    (397, 'rara-dupla', 'Fogo', 3, 10.53, false),
    (398, 'comum', 'Fogo', 3, 0.79, false),
    (399, 'incomum', 'Fogo', 3, 1.88, false),
    (400, 'comum', 'Fogo', 3, 0.91, false),
    (401, 'incomum', 'Fogo', 3, 1.26, false),
    (402, 'comum', 'Fogo', 3, 0.78, false),
    (403, 'comum', 'Fogo', 3, 0.68, false),
    (404, 'rara-dupla', 'Fogo', 3, 8.55, false),
    (405, 'comum', 'Água', 3, 0.91, false),
    (406, 'incomum', 'Água', 3, 1.78, false),
    (407, 'comum', 'Água', 3, 0.93, false),
    (408, 'incomum', 'Água', 3, 1.28, false),
    (409, 'rara-dupla', 'Água', 3, 11.96, false),
    (410, 'comum', 'Escuridão', 3, 0.78, false),
    (411, 'incomum', 'Escuridão', 3, 1.41, false),
    (412, 'comum', 'Água', 3, 1.00, false),
    (413, 'rara-dupla', 'Água', 3, 7.03, false),
    (414, 'rara-dupla', 'Água', 3, 11.02, false),
    (415, 'comum', 'Água', 3, 0.92, false),
    (416, 'comum', 'Água', 3, 0.88, false),
    (417, 'incomum', 'Água', 3, 1.89, false),
    (418, 'comum', 'Água', 3, 0.74, false),
    (419, 'incomum', 'Água', 3, 1.91, false),
    (420, 'incomum', 'Água', 3, 1.96, false),
    (421, 'comum', 'Raios', 3, 0.97, false),
    (422, 'incomum', 'Raios', 3, 1.56, false),
    (423, 'rara-dupla', 'Raios', 3, 8.77, true),
    (424, 'rara-dupla', 'Raios', 3, 11.92, false),
    (425, 'comum', 'Raios', 3, 0.96, false),
    (426, 'incomum', 'Raios', 3, 1.71, false),
    (427, 'rara-dupla', 'Raios', 3, 8.21, false),
    (428, 'comum', 'Raios', 3, 0.67, false),
    (429, 'comum', 'Raios', 3, 0.82, false),
    (430, 'incomum', 'Raios', 3, 2.12, false),
    (431, 'comum', 'Raios', 3, 0.75, false),
    (432, 'incomum', 'Raios', 3, 2.17, false),
    (433, 'rara', 'Raios', 3, 3.60, false),
    (434, 'rara-dupla', 'Raios', 3, 7.63, false),
    (435, 'comum', 'Raios', 3, 0.65, false),
    (436, 'rara-dupla', 'Raios', 3, 10.27, false),
    (437, 'comum', 'Raios', 3, 0.71, false),
    (438, 'rara', 'Raios', 3, 4.27, false),
    (439, 'rara-dupla', 'Raios', 3, 7.39, false),
    (440, 'comum', 'Psíquico', 3, 0.82, false),
    (441, 'incomum', 'Psíquico', 3, 2.10, false),
    (442, 'rara-dupla', 'Psíquico', 3, 7.40, false),
    (443, 'comum', 'Grama', 3, 0.63, false),
    (444, 'rara', 'Grama', 3, 3.85, false),
    (445, 'rara-dupla', 'Psíquico', 3, 10.27, true),
    (446, 'comum', 'Psíquico', 3, 0.90, false),
    (447, 'comum', 'Psíquico', 3, 0.74, false),
    (448, 'rara', 'Psíquico', 3, 3.74, false),
    (449, 'comum', 'Água', 3, 0.69, false),
    (450, 'rara-dupla', 'Água', 3, 10.83, false),
    (451, 'comum', 'Psíquico', 3, 0.99, false),
    (452, 'rara', 'Psíquico', 3, 3.12, false),
    (453, 'comum', 'Psíquico', 3, 0.97, false),
    (454, 'comum', 'Psíquico', 3, 0.85, false),
    (455, 'rara-dupla', 'Psíquico', 3, 7.91, false),
    (456, 'comum', 'Psíquico', 3, 0.99, false),
    (457, 'incomum', 'Psíquico', 3, 1.92, false),
    (458, 'comum', 'Raios', 3, 0.90, false),
    (459, 'comum', 'Psíquico', 3, 0.72, false),
    (460, 'incomum', 'Psíquico', 3, 1.56, false),
    (461, 'comum', 'Psíquico', 3, 0.68, false),
    (462, 'rara', 'Psíquico', 3, 4.49, false),
    (463, 'incomum', 'Psíquico', 3, 2.18, false),
    (464, 'rara', 'Psíquico', 3, 5.93, false),
    (465, 'rara', 'Psíquico', 3, 5.42, false),
    (466, 'comum', 'Lutador', 3, 0.89, false),
    (467, 'incomum', 'Lutador', 3, 2.08, false),
    (468, 'comum', 'Lutador', 3, 0.79, false),
    (469, 'comum', 'Lutador', 3, 0.94, false),
    (470, 'comum', 'Lutador', 3, 0.70, false),
    (471, 'rara', 'Psíquico', 3, 3.87, false),
    (472, 'incomum', 'Psíquico', 3, 1.25, false),
    (473, 'rara-dupla', 'Lutador', 3, 7.88, false),
    (474, 'rara', 'Lutador', 3, 3.15, false),
    (475, 'comum', 'Lutador', 3, 0.74, false),
    (476, 'incomum', 'Lutador', 3, 2.05, false),
    (477, 'rara-dupla', 'Lutador', 3, 7.88, false),
    (478, 'comum', 'Lutador', 3, 0.73, false),
    (479, 'rara-dupla', 'Lutador', 3, 7.03, false),
    (480, 'rara-dupla', 'Raios', 3, 9.01, false),
    (481, 'comum', 'Lutador', 3, 0.73, false),
    (482, 'rara-dupla', 'Lutador', 3, 9.57, false),
    (483, 'incomum', 'Lutador', 3, 1.74, false),
    (484, 'comum', 'Lutador', 3, 0.66, false),
    (485, 'comum', 'Fogo', 3, 0.75, false),
    (486, 'rara', 'Fogo', 3, 4.92, false),
    (487, 'rara-dupla', 'Lutador', 3, 7.34, false),
    (488, 'rara', 'Lutador', 3, 3.94, false),
    (489, 'comum', 'Psíquico', 3, 0.66, false),
    (490, 'incomum', 'Psíquico', 3, 1.67, false),
    (491, 'rara-dupla', 'Psíquico', 3, 9.44, false),
    (492, 'comum', 'Escuridão', 3, 0.74, false),
    (493, 'rara', 'Escuridão', 3, 5.20, false),
    (494, 'comum', 'Escuridão', 3, 0.61, false),
    (495, 'incomum', 'Escuridão', 3, 1.95, false),
    (496, 'comum', 'Escuridão', 3, 0.96, false),
    (497, 'comum', 'Escuridão', 3, 0.94, false),
    (498, 'incomum', 'Escuridão', 3, 1.20, false),
    (499, 'incomum', 'Escuridão', 3, 1.58, false),
    (500, 'comum', 'Escuridão', 3, 0.68, false),
    (501, 'rara-dupla', 'Escuridão', 3, 12.00, false),
    (502, 'comum', 'Escuridão', 3, 0.65, false),
    (503, 'rara-dupla', 'Escuridão', 3, 8.05, false),
    (504, 'comum', 'Escuridão', 3, 0.64, false),
    (505, 'rara-dupla', 'Escuridão', 3, 8.81, false),
    (506, 'incomum', 'Escuridão', 3, 2.02, false),
    (507, 'rara', 'Psíquico', 3, 5.23, false),
    (508, 'rara-dupla', 'Escuridão', 3, 10.91, false),
    (509, 'rara', 'Escuridão', 3, 5.92, false),
    (510, 'incomum', 'Metal', 3, 2.02, false),
    (511, 'rara-dupla', 'Metal', 3, 8.47, false),
    (512, 'comum', 'Escuridão', 3, 0.94, false),
    (513, 'comum', 'Escuridão', 3, 0.61, false),
    (514, 'rara', 'Escuridão', 3, 5.14, false),
    (515, 'rara-dupla', 'Raios', 3, 11.26, false),
    (516, 'comum', 'Dragão', 3, 0.73, false),
    (517, 'incomum', 'Dragão', 3, 2.16, false),
    (518, 'rara-dupla', 'Dragão', 3, 9.55, true),
    (519, 'rara', 'Dragão', 3, 5.25, false),
    (520, 'rara', 'Fogo', 3, 5.71, false),
    (521, 'rara', 'Raios', 3, 3.67, false),
    (522, 'comum', 'Dragão', 3, 0.82, false),
    (523, 'incomum', 'Dragão', 3, 2.20, false),
    (524, 'comum', 'Dragão', 3, 0.96, false),
    (525, 'comum', 'Dragão', 3, 0.89, false),
    (526, 'rara-dupla', 'Dragão', 3, 10.56, false),
    (527, 'comum', 'Normal', 3, 0.97, false),
    (528, 'rara-dupla', 'Normal', 3, 9.82, false),
    (529, 'comum', 'Normal', 3, 0.80, false),
    (530, 'rara-dupla', 'Normal', 3, 7.59, false),
    (531, 'comum', 'Normal', 3, 0.85, false),
    (532, 'incomum', 'Normal', 3, 2.08, false),
    (533, 'rara-dupla', 'Normal', 3, 7.22, false),
    (534, 'comum', 'Normal', 3, 0.76, false),
    (535, 'incomum', 'Normal', 3, 2.02, false),
    (536, 'rara', 'Normal', 3, 4.39, false),
    (537, 'comum', 'Raios', 3, 0.70, false),
    (538, 'rara-dupla', 'Normal', 3, 9.45, false),
    (539, 'comum', 'Normal', 3, 0.66, false),
    (540, 'incomum', 'Normal', 3, 1.92, false),
    (541, 'comum', 'Normal', 3, 0.68, false),
    (542, 'incomum', 'Normal', 3, 1.79, false),
    (543, 'incomum', 'Água', 3, 1.73, false),
    (544, 'rara', 'Normal', 3, 4.16, false),
    (545, 'rara-dupla', 'Normal', 3, 7.23, false),
    (546, 'incomum', 'Treinador', 3, 1.66, false),
    (547, 'incomum', 'Treinador', 3, 1.55, false),
    (548, 'incomum', 'Treinador', 3, 1.51, false),
    (549, 'incomum', 'Treinador', 3, 1.90, false),
    (550, 'comum', 'Treinador', 3, 0.70, false),
    (551, 'incomum', 'Treinador', 3, 1.94, false),
    (552, 'comum', 'Treinador', 3, 0.86, false),
    (553, 'incomum', 'Treinador', 3, 1.56, false),
    (554, 'incomum', 'Treinador', 3, 1.54, false),
    (555, 'comum', 'Treinador', 3, 0.65, false),
    (556, 'incomum', 'Treinador', 3, 1.41, false),
    (557, 'incomum', 'Treinador', 3, 1.45, false),
    (558, 'incomum', 'Treinador', 3, 1.23, false),
    (559, 'comum', 'Treinador', 3, 0.77, false),
    (560, 'incomum', 'Treinador', 3, 1.76, false),
    (561, 'incomum', 'Treinador', 3, 2.07, false),
    (562, 'comum', 'Treinador', 3, 0.81, false),
    (563, 'incomum', 'Treinador', 3, 1.68, false),
    (564, 'comum', 'Treinador', 3, 0.92, false),
    (565, 'incomum', 'Treinador', 3, 1.51, false),
    (566, 'comum', 'Treinador', 3, 0.71, false),
    (567, 'incomum', 'Treinador', 3, 1.95, false),
    (568, 'incomum', 'Treinador', 3, 1.70, false),
    (569, 'incomum', 'Treinador', 3, 1.97, false),
    (570, 'incomum', 'Treinador', 3, 1.29, false),
    (571, 'incomum', 'Treinador', 3, 1.52, false),
    (572, 'incomum', 'Treinador', 3, 1.55, false),
    (573, 'incomum', 'Treinador', 3, 1.26, false),
    (574, 'incomum', 'Treinador', 3, 1.58, false),
    (575, 'incomum', 'Treinador', 3, 1.41, false),
    (576, 'incomum', 'Treinador', 3, 1.58, false),
    (577, 'incomum', 'Treinador', 3, 1.71, false),
    (578, 'comum', 'Treinador', 3, 0.92, false),
    (579, 'comum', 'Treinador', 3, 0.70, false),
    (580, 'incomum', 'Treinador', 3, 2.18, false),
    (581, 'comum', 'Treinador', 3, 0.91, false),
    (582, 'incomum', 'Energia', 3, 1.49, false),
    (583, 'incomum', 'Energia', 3, 1.77, false),
    (584, 'ilustracao-rara', 'Grama', 3, 22.87, false),
    (585, 'ilustracao-rara', 'Grama', 3, 19.51, false),
    (586, 'ilustracao-rara', 'Grama', 3, 21.47, false),
    (587, 'ilustracao-rara', 'Grama', 3, 24.27, false),
    (588, 'ilustracao-rara', 'Fogo', 3, 17.54, false),
    (589, 'ilustracao-rara', 'Fogo', 3, 20.25, false),
    (590, 'ilustracao-rara', 'Fogo', 3, 17.13, false),
    (591, 'ilustracao-rara', 'Fogo', 3, 23.95, false),
    (592, 'ilustracao-rara', 'Água', 3, 22.90, false),
    (593, 'ilustracao-rara', 'Água', 3, 17.73, false),
    (594, 'ilustracao-rara', 'Escuridão', 3, 23.56, false),
    (595, 'ilustracao-rara', 'Raios', 3, 24.67, false),
    (596, 'ilustracao-rara', 'Raios', 3, 21.22, false),
    (597, 'ilustracao-rara', 'Raios', 3, 22.03, false),
    (598, 'ilustracao-rara', 'Água', 3, 24.40, false),
    (599, 'ilustracao-rara', 'Psíquico', 3, 15.15, false),
    (600, 'ilustracao-rara', 'Psíquico', 3, 14.82, false),
    (601, 'ilustracao-rara', 'Psíquico', 3, 15.23, false),
    (602, 'ilustracao-rara', 'Psíquico', 3, 21.30, false),
    (603, 'ilustracao-rara', 'Psíquico', 3, 20.40, false),
    (604, 'ilustracao-rara', 'Psíquico', 3, 20.89, false),
    (605, 'ilustracao-rara', 'Lutador', 3, 20.95, false),
    (606, 'ilustracao-rara', 'Lutador', 3, 19.33, false),
    (607, 'ilustracao-rara', 'Lutador', 3, 24.55, false),
    (608, 'ilustracao-rara', 'Lutador', 3, 19.77, false),
    (609, 'ilustracao-rara', 'Escuridão', 3, 23.11, false),
    (610, 'ilustracao-rara', 'Escuridão', 3, 21.55, false),
    (611, 'ilustracao-rara', 'Escuridão', 3, 20.53, false),
    (612, 'ilustracao-rara', 'Metal', 3, 19.61, false),
    (613, 'ilustracao-rara', 'Dragão', 3, 22.41, false),
    (614, 'ilustracao-rara', 'Dragão', 3, 14.57, false),
    (615, 'ilustracao-rara', 'Normal', 3, 19.93, false),
    (616, 'ilustracao-rara', 'Raios', 3, 19.39, false),
    (617, 'rara-ultra', 'Grama', 3, 34.89, false),
    (618, 'rara-ultra', 'Raios', 3, 41.38, false),
    (619, 'rara-ultra', 'Normal', 3, 31.43, false),
    (620, 'rara-ultra', 'Treinador', 3, 44.21, false),
    (621, 'rara-ultra', 'Treinador', 3, 29.74, false),
    (622, 'rara-ultra', 'Treinador', 3, 44.77, false),
    (623, 'rara-ultra', 'Treinador', 3, 46.05, false),
    (624, 'rara-ultra', 'Treinador', 3, 47.17, false),
    (625, 'rara-ultra', 'Treinador', 3, 44.93, false),
    (626, 'rara-ultra', 'Treinador', 3, 34.75, false),
    (627, 'rara-ultra', 'Treinador', 3, 43.98, false),
    (628, 'rara-ultra', 'Treinador', 3, 48.55, false),
    (629, 'rara-ultra', 'Treinador', 3, 37.33, false),
    (630, 'rara-ultra', 'Treinador', 3, 43.52, false),
    (631, 'rara-mega-ataque', 'Água', 3, 95.92, false),
    (632, 'rara-mega-ataque', 'Raios', 3, 94.56, false),
    (633, 'rara-mega-ataque', 'Lutador', 3, 90.69, false),
    (634, 'rara-mega-ataque', 'Lutador', 3, 98.93, false),
    (635, 'rara-mega-ataque', 'Psíquico', 3, 96.91, false),
    (636, 'rara-mega-ataque', 'Escuridão', 3, 98.56, false),
    (637, 'rara-mega-ataque', 'Dragão', 3, 94.59, false),
    (638, 'ilustracao-rara-especial', 'Grama', 3, 74.05, false),
    (639, 'ilustracao-rara-especial', 'Fogo', 3, 65.57, false),
    (640, 'ilustracao-rara-especial', 'Água', 3, 63.83, false),
    (641, 'ilustracao-rara-especial', 'Água', 3, 56.66, false),
    (642, 'ilustracao-rara-especial', 'Raios', 3, 66.17, false),
    (643, 'ilustracao-rara-especial', 'Raios', 3, 70.96, false),
    (644, 'ilustracao-rara-especial', 'Raios', 3, 64.06, false),
    (645, 'ilustracao-rara-especial', 'Raios', 3, 75.88, false),
    (646, 'ilustracao-rara-especial', 'Psíquico', 3, 55.19, false),
    (647, 'ilustracao-rara-especial', 'Psíquico', 3, 67.89, false),
    (648, 'ilustracao-rara-especial', 'Lutador', 3, 66.72, false),
    (649, 'ilustracao-rara-especial', 'Lutador', 3, 65.94, false),
    (650, 'ilustracao-rara-especial', 'Psíquico', 3, 72.60, false),
    (651, 'ilustracao-rara-especial', 'Escuridão', 3, 57.37, false),
    (652, 'ilustracao-rara-especial', 'Escuridão', 3, 58.40, false),
    (653, 'ilustracao-rara-especial', 'Escuridão', 3, 55.57, false),
    (654, 'ilustracao-rara-especial', 'Escuridão', 3, 64.85, false),
    (655, 'ilustracao-rara-especial', 'Metal', 3, 57.79, false),
    (656, 'ilustracao-rara-especial', 'Dragão', 3, 59.57, false),
    (657, 'ilustracao-rara-especial', 'Treinador', 3, 62.65, false),
    (658, 'ilustracao-rara-especial', 'Treinador', 3, 66.45, false),
    (659, 'ilustracao-rara-especial', 'Treinador', 3, 72.59, false),
    (660, 'mega-hiper-rara', 'Fogo', 3, 125.15, true),
    (661, 'mega-hiper-rara', 'Dragão', 3, 114.25, true),
    (662, 'comum', 'Grama', 4, 0.97, false),
    (663, 'comum', 'Grama', 4, 0.92, false),
    (664, 'rara', 'Grama', 4, 5.28, false),
    (665, 'rara-dupla', 'Grama', 4, 10.92, false),
    (666, 'comum', 'Grama', 4, 0.75, false),
    (667, 'comum', 'Grama', 4, 0.73, false),
    (668, 'incomum', 'Grama', 4, 1.36, false),
    (669, 'rara', 'Grama', 4, 4.28, false),
    (670, 'comum', 'Grama', 4, 0.65, false),
    (671, 'incomum', 'Grama', 4, 2.10, false),
    (672, 'comum', 'Fogo', 4, 0.67, false),
    (673, 'comum', 'Fogo', 4, 0.99, false),
    (674, 'rara-dupla', 'Fogo', 4, 8.19, true),
    (675, 'rara', 'Fogo', 4, 3.59, false),
    (676, 'comum', 'Fogo', 4, 0.98, false),
    (677, 'incomum', 'Fogo', 4, 1.24, false),
    (678, 'rara', 'Fogo', 4, 5.56, false),
    (679, 'rara-dupla', 'Fogo', 4, 11.96, false),
    (680, 'comum', 'Fogo', 4, 0.65, false),
    (681, 'incomum', 'Fogo', 4, 1.81, false),
    (682, 'comum', 'Água', 4, 0.78, false),
    (683, 'comum', 'Água', 4, 0.94, false),
    (684, 'comum', 'Água', 4, 0.73, false),
    (685, 'comum', 'Água', 4, 0.68, false),
    (686, 'incomum', 'Água', 4, 1.80, false),
    (687, 'rara', 'Água', 4, 4.44, false),
    (688, 'comum', 'Água', 4, 0.80, false),
    (689, 'comum', 'Água', 4, 0.70, false),
    (690, 'rara-dupla', 'Raios', 4, 11.07, false),
    (691, 'comum', 'Raios', 4, 0.75, false),
    (692, 'comum', 'Raios', 4, 0.67, false),
    (693, 'comum', 'Raios', 4, 0.91, false),
    (694, 'comum', 'Raios', 4, 0.90, false),
    (695, 'rara', 'Raios', 4, 3.03, false),
    (696, 'comum', 'Psíquico', 4, 0.65, false),
    (697, 'rara-dupla', 'Psíquico', 4, 11.23, false),
    (698, 'comum', 'Psíquico', 4, 0.83, false),
    (699, 'incomum', 'Psíquico', 4, 1.48, false),
    (700, 'incomum', 'Psíquico', 4, 1.59, false),
    (701, 'incomum', 'Psíquico', 4, 1.97, false),
    (702, 'rara-dupla', 'Psíquico', 4, 9.04, false),
    (703, 'comum', 'Psíquico', 4, 0.80, false),
    (704, 'comum', 'Psíquico', 4, 0.75, false),
    (705, 'incomum', 'Psíquico', 4, 1.94, false),
    (706, 'rara', 'Psíquico', 4, 4.57, false),
    (707, 'comum', 'Psíquico', 4, 0.89, false),
    (708, 'incomum', 'Psíquico', 4, 1.59, false),
    (709, 'incomum', 'Lutador', 4, 1.51, false),
    (710, 'comum', 'Lutador', 4, 0.67, false),
    (711, 'incomum', 'Lutador', 4, 1.90, false),
    (712, 'comum', 'Lutador', 4, 0.69, false),
    (713, 'comum', 'Lutador', 4, 0.79, false),
    (714, 'rara', 'Lutador', 4, 5.36, false),
    (715, 'comum', 'Escuridão', 4, 0.79, false),
    (716, 'incomum', 'Escuridão', 4, 1.96, false),
    (717, 'rara-dupla', 'Escuridão', 4, 10.20, true),
    (718, 'comum', 'Escuridão', 4, 0.89, false),
    (719, 'incomum', 'Escuridão', 4, 2.17, false),
    (720, 'comum', 'Escuridão', 4, 0.82, false),
    (721, 'comum', 'Escuridão', 4, 0.83, false),
    (722, 'rara-dupla', 'Escuridão', 4, 11.88, true),
    (723, 'incomum', 'Escuridão', 4, 1.70, false),
    (724, 'comum', 'Escuridão', 4, 0.60, false),
    (725, 'comum', 'Escuridão', 4, 0.83, false),
    (726, 'comum', 'Escuridão', 4, 0.90, false),
    (727, 'incomum', 'Escuridão', 4, 1.95, false),
    (728, 'comum', 'Escuridão', 4, 0.68, false),
    (729, 'rara', 'Escuridão', 4, 5.79, false),
    (730, 'incomum', 'Escuridão', 4, 2.15, false),
    (731, 'rara-dupla', 'Metal', 4, 8.50, false),
    (732, 'comum', 'Metal', 4, 0.98, false),
    (733, 'incomum', 'Metal', 4, 1.70, false),
    (734, 'comum', 'Metal', 4, 0.83, false),
    (735, 'comum', 'Metal', 4, 0.98, false),
    (736, 'incomum', 'Metal', 4, 1.24, false),
    (737, 'comum', 'Normal', 4, 0.83, false),
    (738, 'incomum', 'Normal', 4, 2.02, false),
    (739, 'comum', 'Normal', 4, 0.67, false),
    (740, 'rara', 'Normal', 4, 5.73, false),
    (741, 'comum', 'Normal', 4, 0.97, false),
    (742, 'comum', 'Normal', 4, 0.90, false),
    (743, 'incomum', 'Normal', 4, 1.89, false),
    (744, 'comum', 'Normal', 4, 0.77, false),
    (745, 'rara-dupla', 'Normal', 4, 7.21, true),
    (746, 'incomum', 'Treinador', 4, 2.04, false),
    (747, 'incomum', 'Treinador', 4, 1.23, false),
    (748, 'incomum', 'Treinador', 4, 1.56, false),
    (749, 'incomum', 'Treinador', 4, 2.17, false),
    (750, 'incomum', 'Treinador', 4, 1.99, false),
    (751, 'incomum', 'Treinador', 4, 1.42, false),
    (752, 'incomum', 'Treinador', 4, 1.30, false),
    (753, 'incomum', 'Treinador', 4, 1.20, false),
    (754, 'incomum', 'Treinador', 4, 1.76, false),
    (755, 'incomum', 'Treinador', 4, 2.12, false),
    (756, 'ilustracao-rara', 'Grama', 4, 15.21, false),
    (757, 'ilustracao-rara', 'Grama', 4, 18.49, false),
    (758, 'ilustracao-rara', 'Água', 4, 24.67, false),
    (759, 'ilustracao-rara', 'Água', 4, 18.32, false),
    (760, 'ilustracao-rara', 'Raios', 4, 22.02, false),
    (761, 'ilustracao-rara', 'Psíquico', 4, 21.19, false),
    (762, 'ilustracao-rara', 'Lutador', 4, 15.59, false),
    (763, 'ilustracao-rara', 'Escuridão', 4, 21.35, false),
    (764, 'ilustracao-rara', 'Escuridão', 4, 23.08, false),
    (765, 'ilustracao-rara', 'Metal', 4, 18.98, false),
    (766, 'ilustracao-rara', 'Normal', 4, 16.36, false),
    (767, 'ilustracao-rara', 'Normal', 4, 14.68, false),
    (768, 'ilustracao-rara', 'Normal', 4, 24.19, false),
    (769, 'rara-ultra', 'Grama', 4, 47.92, false),
    (770, 'rara-ultra', 'Fogo', 4, 40.53, false),
    (771, 'rara-ultra', 'Fogo', 4, 28.87, false),
    (772, 'rara-ultra', 'Raios', 4, 47.85, false),
    (773, 'rara-ultra', 'Psíquico', 4, 28.72, false),
    (774, 'rara-ultra', 'Escuridão', 4, 35.52, false),
    (775, 'rara-ultra', 'Metal', 4, 37.71, false),
    (776, 'rara-ultra', 'Normal', 4, 30.81, false),
    (777, 'rara-ultra', 'Treinador', 4, 32.25, false),
    (778, 'rara-ultra', 'Treinador', 4, 42.17, false),
    (779, 'rara-ultra', 'Treinador', 4, 39.59, false),
    (780, 'rara-ultra', 'Treinador', 4, 33.12, false),
    (781, 'rara-ultra', 'Treinador', 4, 47.50, false),
    (782, 'rara-ultra', 'Treinador', 4, 39.32, false),
    (783, 'rara-ultra', 'Treinador', 4, 34.10, false),
    (784, 'rara-ultra', 'Treinador', 4, 29.57, false),
    (785, 'rara-ultra', 'Energia', 4, 39.11, false),
    (786, 'ilustracao-rara-especial', 'Fogo', 4, 60.12, false),
    (787, 'ilustracao-rara-especial', 'Raios', 4, 75.66, false),
    (788, 'ilustracao-rara-especial', 'Escuridão', 4, 71.90, false),
    (789, 'ilustracao-rara-especial', 'Normal', 4, 73.03, false),
    (790, 'ilustracao-rara-especial', 'Treinador', 4, 74.58, false),
    (791, 'mega-hiper-rara', 'Fogo', 4, 114.71, true)
on conflict (numero) do update set
    raridade = excluded.raridade, tipo = excluded.tipo,
    colecao = excluded.colecao, taxa = excluded.taxa,
    destaque = excluded.destaque;

-- ============================================================
-- FUNÇÕES INTERNAS (sem grant: o cliente não chama direto)
-- ============================================================

create or replace function public.dex_garantir_estado(p_user uuid)
returns void
language plpgsql security definer set search_path = public
as $$
begin
    insert into public.dex_estado (user_id) values (p_user)
    on conflict (user_id) do nothing;
end;
$$;

create or replace function public.dex_estado_json(p_user uuid)
returns jsonb
language plpgsql security definer set search_path = public
as $$
declare
    e public.dex_estado%rowtype;
begin
    select * into e from public.dex_estado where user_id = p_user;
    return jsonb_build_object(
        'saldo', e.saldo,
        'niveis', e.niveis,
        'possuidas', to_jsonb(e.possuidas),
        'deck', to_jsonb(e.deck),
        'copias', e.copias,
        'niveisCartas', e.niveis_cartas,
        'conta', e.conta,
        'identidade', e.identidade,
        'mudancasNickRestantes', e.mudancas_nick_restantes
    );
end;
$$;

-- renda passiva do baralho: taxa real das cartas do deck x tempo
-- decorrido no relógio do servidor. Até 5 min rende 100% (jogo
-- aberto coletando); acima disso 50% com teto de 8 horas — a
-- mesma regra do ganho offline do cliente.
create or replace function public.dex_coletar_renda_interno(p_user uuid)
returns jsonb
language plpgsql security definer set search_path = public
as $$
declare
    e public.dex_estado%rowtype;
    v_taxa numeric := 0;
    v_segundos numeric;
    v_ganho numeric := 0;
begin
    select * into e from public.dex_estado
     where user_id = p_user for update;

    select coalesce(sum(c.taxa * (array[1, 1.3, 1.7, 2.25, 3])[
               least(5, greatest(1, coalesce((e.niveis_cartas ->> n::text)::int, 1)))]), 0)
      into v_taxa
      from unnest(e.deck) as n
      join public.dex_catalogo c on c.numero = n
     where n = any (e.possuidas);

    v_segundos := greatest(0, extract(epoch from (now() - e.ultimo_coleta)));
    v_ganho := floor(v_taxa * least(v_segundos, 8 * 3600)
                     * (case when v_segundos > 300 then 0.5 else 1 end) * 100) / 100;

    update public.dex_estado
       set saldo = saldo + v_ganho,
           ultimo_coleta = now(),
           atualizado_em = now()
     where user_id = p_user;

    return jsonb_build_object('ganho', v_ganho, 'segundos', floor(v_segundos),
                              'taxa', v_taxa);
end;
$$;

-- XP da conta + prêmio de 50 moedas x nível, curva igual à do
-- cliente: max(20, floor(4 * nivel^1.9)), teto nível 100
create or replace function public.dex_aplicar_xp_interno(p_user uuid, p_xp int)
returns jsonb
language plpgsql security definer set search_path = public
as $$
declare
    e public.dex_estado%rowtype;
    v_nivel int;
    v_xp int;
    v_moedas numeric := 0;
    v_ganhos int := 0;
    v_custo int;
begin
    if p_xp is null or p_xp <= 0 then
        return jsonb_build_object('moedas_nivel', 0, 'niveis_ganhos', 0);
    end if;

    select * into e from public.dex_estado
     where user_id = p_user for update;

    v_nivel := least(100, greatest(1, coalesce((e.conta ->> 'nivel')::int, 1)));
    v_xp := greatest(0, coalesce((e.conta ->> 'xp')::int, 0)) + p_xp;

    while v_nivel < 100 loop
        v_custo := greatest(20, floor(4 * power(v_nivel, 1.9))::int);
        exit when v_xp < v_custo;
        v_xp := v_xp - v_custo;
        v_nivel := v_nivel + 1;
        v_ganhos := v_ganhos + 1;
        v_moedas := v_moedas + 50 * v_nivel;
    end loop;

    update public.dex_estado
       set conta = jsonb_build_object('nivel', v_nivel, 'xp', v_xp),
           saldo = saldo + v_moedas,
           atualizado_em = now()
     where user_id = p_user;

    return jsonb_build_object('moedas_nivel', v_moedas,
                              'niveis_ganhos', v_ganhos,
                              'nivel_conta', v_nivel);
end;
$$;

-- reconcilia o que as trocas moveram em colecao_cartas com o
-- estado (possuidas/copias). Também completa colecao_cartas com
-- cartas antigas do save que ainda não estavam lá.
create or replace function public.dex_reconciliar_trocas_interno(p_user uuid)
returns void
language plpgsql security definer set search_path = public
as $$
declare
    e public.dex_estado%rowtype;
    r record;
    v_delta int;
    v_copias int;
begin
    select * into e from public.dex_estado
     where user_id = p_user for update;

    -- backfill: carta possuída sem linha na coleção de trocas entra com 1
    insert into public.colecao_cartas (user_id, carta_numero, quantidade)
    select p_user, n, 1 from unnest(e.possuidas) as n
     where not exists (
        select 1 from public.colecao_cartas cc
         where cc.user_id = p_user and cc.carta_numero = n);

    insert into public.dex_colecao_esperada (user_id, carta_numero, quantidade)
    select cc.user_id, cc.carta_numero, cc.quantidade
      from public.colecao_cartas cc
     where cc.user_id = p_user
       and not exists (
        select 1 from public.dex_colecao_esperada x
         where x.user_id = cc.user_id and x.carta_numero = cc.carta_numero)
    on conflict (user_id, carta_numero) do nothing;

    -- diferença entre o atual e o esperado = troca que aconteceu
    for r in
        select coalesce(cc.carta_numero, x.carta_numero) as numero,
               coalesce(cc.quantidade, 0) as atual,
               coalesce(x.quantidade, 0) as esperado
          from public.colecao_cartas cc
          full outer join public.dex_colecao_esperada x
            on x.user_id = cc.user_id and x.carta_numero = cc.carta_numero
         where coalesce(cc.user_id, x.user_id) = p_user
           and coalesce(cc.quantidade, 0) <> coalesce(x.quantidade, 0)
    loop
        v_delta := r.atual - r.esperado;
        v_copias := greatest(0,
            coalesce((e.copias ->> r.numero::text)::int, 0) + v_delta);
        e.copias := jsonb_set(e.copias, array[r.numero::text],
                              to_jsonb(v_copias), true);
        if r.atual > 0 and not (r.numero = any (e.possuidas)) then
            e.possuidas := e.possuidas || r.numero;
        elsif r.atual <= 0 then
            e.possuidas := array_remove(e.possuidas, r.numero);
            e.deck := array_remove(e.deck, r.numero);
        end if;
        if r.atual > 0 then
            insert into public.dex_colecao_esperada (user_id, carta_numero, quantidade)
            values (p_user, r.numero, r.atual)
            on conflict (user_id, carta_numero)
            do update set quantidade = excluded.quantidade;
        else
            delete from public.dex_colecao_esperada
             where user_id = p_user and carta_numero = r.numero;
        end if;
    end loop;

    update public.dex_estado
       set possuidas = e.possuidas, copias = e.copias, deck = e.deck,
           atualizado_em = now()
     where user_id = p_user;
end;
$$;

-- soma 1 cópia física (colecao_cartas + esperado juntos, pra
-- reconciliação não confundir com troca)
create or replace function public.dex_somar_copia_fisica(p_user uuid, p_numero int)
returns void
language plpgsql security definer set search_path = public
as $$
declare
    v_qtd int;
begin
    update public.colecao_cartas
       set quantidade = quantidade + 1
     where user_id = p_user and carta_numero = p_numero
    returning quantidade into v_qtd;
    if v_qtd is null then
        insert into public.colecao_cartas (user_id, carta_numero, quantidade)
        values (p_user, p_numero, 1);
        v_qtd := 1;
    end if;
    insert into public.dex_colecao_esperada (user_id, carta_numero, quantidade)
    values (p_user, p_numero, v_qtd)
    on conflict (user_id, carta_numero)
    do update set quantidade = excluded.quantidade;
end;
$$;

revoke execute on function public.dex_garantir_estado(uuid),
    public.dex_estado_json(uuid), public.dex_coletar_renda_interno(uuid),
    public.dex_aplicar_xp_interno(uuid, int),
    public.dex_reconciliar_trocas_interno(uuid),
    public.dex_somar_copia_fisica(uuid, int)
    from public, anon, authenticated;

-- ============================================================
-- RPCs DO CLIENTE (grant só para usuário logado)
-- ============================================================

-- estado completo ao entrar: reconcilia trocas, coleta a renda
-- do tempo fora e devolve tudo + a taxa fixa de cada carta
create or replace function public.obter_estado_jogo()
returns jsonb
language plpgsql security definer set search_path = public
as $$
declare
    v_user uuid := auth.uid();
    v_coleta jsonb;
begin
    if v_user is null then
        return jsonb_build_object('ok', false, 'motivo', 'sem-sessao');
    end if;
    perform public.dex_garantir_estado(v_user);
    perform public.dex_reconciliar_trocas_interno(v_user);
    v_coleta := public.dex_coletar_renda_interno(v_user);
    return jsonb_build_object(
        'ok', true,
        'estado', public.dex_estado_json(v_user),
        'ganho_renda', v_coleta -> 'ganho',
        'segundos_fora', v_coleta -> 'segundos',
        'taxas', (select jsonb_object_agg(numero::text, taxa)
                    from public.dex_catalogo)
    );
end;
$$;

create or replace function public.coletar_renda()
returns jsonb
language plpgsql security definer set search_path = public
as $$
declare
    v_user uuid := auth.uid();
    v_coleta jsonb;
begin
    if v_user is null then
        return jsonb_build_object('ok', false, 'motivo', 'sem-sessao');
    end if;
    perform public.dex_garantir_estado(v_user);
    v_coleta := public.dex_coletar_renda_interno(v_user);
    return jsonb_build_object(
        'ok', true,
        'ganho', v_coleta -> 'ganho',
        'saldo', (select saldo from public.dex_estado where user_id = v_user)
    );
end;
$$;

-- comprar booster: preço, sorteio (com promoção e anti-frustração
-- iguais aos do cliente), cópias, coleção de trocas e XP — tudo
-- aqui dentro, numa transação só. O cliente só informa a coleção.
create or replace function public.comprar_booster(p_colecao int)
returns jsonb
language plpgsql security definer set search_path = public
as $$
declare
    v_user uuid := auth.uid();
    e public.dex_estado%rowtype;
    v_tier text;
    v_cfg public.dex_raridades%rowtype;
    v_nivel_tier int;
    v_chance numeric;
    v_cartas int[] := '{}';
    v_novas boolean[] := '{}';
    v_snapshot int[];
    v_novas_count int := 0;
    v_xp int := 15;
    i int;
    v_rar_final text;
    v_pool int[];
    v_pool_novas int[];
    v_pool_rep int[];
    v_ratio numeric;
    v_peso numeric;
    v_numero int;
    v_eh_nova boolean;
    v_resultado_xp jsonb;
begin
    if v_user is null then
        return jsonb_build_object('ok', false, 'motivo', 'sem-sessao');
    end if;

    select tier_base into v_tier from public.dex_colecoes where colecao = p_colecao;
    if v_tier is null then
        return jsonb_build_object('ok', false, 'motivo', 'colecao-invalida');
    end if;
    select * into v_cfg from public.dex_raridades where id = v_tier;

    perform public.dex_garantir_estado(v_user);
    perform public.dex_reconciliar_trocas_interno(v_user);
    perform public.dex_coletar_renda_interno(v_user);

    select * into e from public.dex_estado where user_id = v_user for update;
    v_nivel_tier := coalesce((e.niveis ->> v_tier)::int, 0);

    if v_nivel_tier <= 0 then
        return jsonb_build_object('ok', false, 'motivo', 'tier-bloqueado',
                                  'estado', public.dex_estado_json(v_user));
    end if;
    if e.saldo < v_cfg.preco then
        return jsonb_build_object('ok', false, 'motivo', 'saldo-insuficiente',
                                  'estado', public.dex_estado_json(v_user));
    end if;

    -- chance de promoção: faixa a cada 10 níveis, já valendo no nível 1
    v_chance := least(v_cfg.chance_promover_max,
                      floor((v_nivel_tier + 9) / 10.0)
                      * (v_cfg.chance_promover_max / 10.0));

    v_snapshot := e.possuidas;

    for i in 1..6 loop
        v_rar_final := v_tier;
        if v_cfg.promove_para is not null and random() * 100 < v_chance then
            v_rar_final := v_cfg.promove_para;
        end if;

        -- pool em cascata: raridade final -> tier base -> coleção inteira
        select array_agg(numero) into v_pool from public.dex_catalogo
         where colecao = p_colecao and raridade = v_rar_final;
        if v_pool is null then
            select array_agg(numero) into v_pool from public.dex_catalogo
             where colecao = p_colecao and raridade = v_tier;
        end if;
        if v_pool is null then
            select array_agg(numero) into v_pool from public.dex_catalogo
             where colecao = p_colecao;
        end if;

        select array_agg(n) into v_pool_novas from unnest(v_pool) as n
         where not (n = any (v_snapshot));
        select array_agg(n) into v_pool_rep from unnest(v_pool) as n
         where n = any (v_snapshot);

        if v_pool_novas is null or v_pool_rep is null then
            v_numero := v_pool[1 + floor(random() * array_length(v_pool, 1))::int];
        else
            v_ratio := array_length(v_pool_rep, 1)::numeric
                       / array_length(v_pool, 1);
            if i = 6 and v_novas_count = 0 and v_ratio < 0.75 then
                -- piedade suave: 6ª carta garante descoberta
                v_numero := v_pool_novas[1 + floor(random()
                    * array_length(v_pool_novas, 1))::int];
            else
                v_peso := case when v_ratio < 0.75 then 3
                               when v_ratio < 0.9 then 2 else 1.5 end;
                if random() * (array_length(v_pool_novas, 1) * v_peso
                               + array_length(v_pool_rep, 1))
                   < array_length(v_pool_novas, 1) * v_peso then
                    v_numero := v_pool_novas[1 + floor(random()
                        * array_length(v_pool_novas, 1))::int];
                else
                    v_numero := v_pool_rep[1 + floor(random()
                        * array_length(v_pool_rep, 1))::int];
                end if;
            end if;
        end if;

        v_eh_nova := not (v_numero = any (v_snapshot))
                     and not (v_numero = any (v_cartas));
        if not (v_numero = any (v_snapshot)) then
            v_novas_count := v_novas_count + 1;
        end if;
        if v_eh_nova then
            v_xp := v_xp + 30;
            if exists (select 1 from public.dex_catalogo
                        where numero = v_numero and destaque) then
                v_xp := v_xp + 100;
            end if;
        end if;

        v_cartas := v_cartas || v_numero;
        v_novas := v_novas || v_eh_nova;
    end loop;

    -- debita e credita as cartas (possuidas, cópias de evolução
    -- e coleção física de trocas, tudo junto)
    e.saldo := e.saldo - v_cfg.preco;
    foreach v_numero in array v_cartas loop
        if not (v_numero = any (e.possuidas)) then
            e.possuidas := e.possuidas || v_numero;
        end if;
        e.copias := jsonb_set(e.copias, array[v_numero::text],
            to_jsonb(coalesce((e.copias ->> v_numero::text)::int, 0) + 1), true);
        perform public.dex_somar_copia_fisica(v_user, v_numero);
    end loop;

    update public.dex_estado
       set saldo = e.saldo, possuidas = e.possuidas, copias = e.copias,
           atualizado_em = now()
     where user_id = v_user;

    v_resultado_xp := public.dex_aplicar_xp_interno(v_user, v_xp);

    return jsonb_build_object(
        'ok', true,
        'cartas', to_jsonb(v_cartas),
        'novas', to_jsonb(v_novas),
        'preco', v_cfg.preco,
        'moedas_nivel', v_resultado_xp -> 'moedas_nivel',
        'nivel_conta', v_resultado_xp -> 'nivel_conta',
        'estado', public.dex_estado_json(v_user)
    );
end;
$$;

create or replace function public.comprar_upgrade(p_tier text)
returns jsonb
language plpgsql security definer set search_path = public
as $$
declare
    v_user uuid := auth.uid();
    e public.dex_estado%rowtype;
    v_cfg public.dex_raridades%rowtype;
    v_nivel int;
    v_custo numeric;
    v_resultado_xp jsonb;
begin
    if v_user is null then
        return jsonb_build_object('ok', false, 'motivo', 'sem-sessao');
    end if;
    select * into v_cfg from public.dex_raridades where id = p_tier;
    if not found then
        return jsonb_build_object('ok', false, 'motivo', 'tier-invalido');
    end if;

    perform public.dex_garantir_estado(v_user);
    perform public.dex_coletar_renda_interno(v_user);
    select * into e from public.dex_estado where user_id = v_user for update;

    v_nivel := coalesce((e.niveis ->> p_tier)::int, 0);
    if v_nivel >= 100 then
        return jsonb_build_object('ok', false, 'motivo', 'nivel-maximo',
                                  'estado', public.dex_estado_json(v_user));
    end if;

    v_custo := round(400 * v_cfg.multiplicador_custo
                     * power(1.065, v_nivel) / 10) * 10;
    if e.saldo < v_custo then
        return jsonb_build_object('ok', false, 'motivo', 'saldo-insuficiente',
                                  'estado', public.dex_estado_json(v_user));
    end if;

    update public.dex_estado
       set saldo = saldo - v_custo,
           niveis = jsonb_set(niveis, array[p_tier], to_jsonb(v_nivel + 1), true),
           atualizado_em = now()
     where user_id = v_user;

    v_resultado_xp := public.dex_aplicar_xp_interno(
        v_user, 40 + 15 * (v_cfg.ordem - 1));

    return jsonb_build_object(
        'ok', true, 'custo', v_custo, 'novo_nivel', v_nivel + 1,
        'moedas_nivel', v_resultado_xp -> 'moedas_nivel',
        'nivel_conta', v_resultado_xp -> 'nivel_conta',
        'estado', public.dex_estado_json(v_user)
    );
end;
$$;

create or replace function public.evoluir_carta(p_numero int)
returns jsonb
language plpgsql security definer set search_path = public
as $$
declare
    v_user uuid := auth.uid();
    e public.dex_estado%rowtype;
    v_raridade text;
    v_custos int[];
    v_nivel int;
    v_custo int;
    v_copias int;
    v_qtd int;
    v_resultado_xp jsonb;
begin
    if v_user is null then
        return jsonb_build_object('ok', false, 'motivo', 'sem-sessao');
    end if;
    select raridade into v_raridade from public.dex_catalogo where numero = p_numero;
    if v_raridade is null then
        return jsonb_build_object('ok', false, 'motivo', 'carta-invalida');
    end if;
    select custo_evolucao into v_custos from public.dex_raridades where id = v_raridade;

    perform public.dex_garantir_estado(v_user);
    perform public.dex_reconciliar_trocas_interno(v_user);
    select * into e from public.dex_estado where user_id = v_user for update;

    if not (p_numero = any (e.possuidas)) then
        return jsonb_build_object('ok', false, 'motivo', 'nao-possui',
                                  'estado', public.dex_estado_json(v_user));
    end if;
    v_nivel := least(5, greatest(1,
        coalesce((e.niveis_cartas ->> p_numero::text)::int, 1)));
    if v_nivel >= 5 then
        return jsonb_build_object('ok', false, 'motivo', 'nivel-maximo',
                                  'estado', public.dex_estado_json(v_user));
    end if;
    v_custo := v_custos[v_nivel];
    v_copias := coalesce((e.copias ->> p_numero::text)::int, 0);
    if v_copias < v_custo then
        return jsonb_build_object('ok', false, 'motivo', 'copias-insuficientes',
                                  'estado', public.dex_estado_json(v_user));
    end if;

    update public.dex_estado
       set copias = jsonb_set(copias, array[p_numero::text],
                              to_jsonb(v_copias - v_custo), true),
           niveis_cartas = jsonb_set(niveis_cartas, array[p_numero::text],
                                     to_jsonb(v_nivel + 1), true),
           atualizado_em = now()
     where user_id = v_user;

    -- as cópias gastas saem também da coleção física (sobra pelo
    -- menos 1: a carta continua sendo do jogador)
    update public.colecao_cartas
       set quantidade = greatest(1, quantidade - v_custo)
     where user_id = v_user and carta_numero = p_numero
    returning quantidade into v_qtd;
    if v_qtd is not null then
        insert into public.dex_colecao_esperada (user_id, carta_numero, quantidade)
        values (v_user, p_numero, v_qtd)
        on conflict (user_id, carta_numero)
        do update set quantidade = excluded.quantidade;
    end if;

    v_resultado_xp := public.dex_aplicar_xp_interno(
        v_user, (array[40, 90, 170, 280])[v_nivel]);

    return jsonb_build_object(
        'ok', true, 'novo_nivel', v_nivel + 1,
        'moedas_nivel', v_resultado_xp -> 'moedas_nivel',
        'nivel_conta', v_resultado_xp -> 'nivel_conta',
        'estado', public.dex_estado_json(v_user)
    );
end;
$$;

-- únicas coisas que o cliente ainda grava: baralho (validado
-- contra as cartas que ele realmente tem) e identidade visual
create or replace function public.salvar_preferencias(p_deck jsonb, p_identidade jsonb)
returns jsonb
language plpgsql security definer set search_path = public
as $$
declare
    v_user uuid := auth.uid();
    e public.dex_estado%rowtype;
    v_deck int[] := '{}';
    v_item jsonb;
    v_numero int;
begin
    if v_user is null then
        return jsonb_build_object('ok', false, 'motivo', 'sem-sessao');
    end if;
    perform public.dex_garantir_estado(v_user);
    select * into e from public.dex_estado where user_id = v_user for update;

    if p_deck is not null and jsonb_typeof(p_deck) = 'array' then
        for v_item in select * from jsonb_array_elements(p_deck) loop
            exit when array_length(v_deck, 1) >= 3;
            if jsonb_typeof(v_item) = 'number' then
                v_numero := (v_item #>> '{}')::int;
                if v_numero = any (e.possuidas)
                   and not (v_numero = any (v_deck)) then
                    v_deck := v_deck || v_numero;
                end if;
            end if;
        end loop;
    end if;

    if p_identidade is not null
       and (jsonb_typeof(p_identidade) <> 'object'
            or length(p_identidade::text) > 10000) then
        p_identidade := null;
    end if;

    -- coletar antes de trocar o baralho: a renda até aqui é do deck antigo
    perform public.dex_coletar_renda_interno(v_user);

    update public.dex_estado
       set deck = v_deck,
           identidade = coalesce(p_identidade, identidade),
           atualizado_em = now()
     where user_id = v_user;

    return jsonb_build_object('ok', true);
end;
$$;

-- mudança de nick: cota gratuita ou 5.000 moedas, decidido aqui
create or replace function public.cobrar_mudanca_nick()
returns jsonb
language plpgsql security definer set search_path = public
as $$
declare
    v_user uuid := auth.uid();
    e public.dex_estado%rowtype;
begin
    if v_user is null then
        return jsonb_build_object('ok', false, 'motivo', 'sem-sessao');
    end if;
    perform public.dex_garantir_estado(v_user);
    perform public.dex_coletar_renda_interno(v_user);
    select * into e from public.dex_estado where user_id = v_user for update;

    if e.mudancas_nick_restantes > 0 then
        update public.dex_estado
           set mudancas_nick_restantes = mudancas_nick_restantes - 1,
               atualizado_em = now()
         where user_id = v_user;
        return jsonb_build_object('ok', true, 'gratis', true,
            'restantes', e.mudancas_nick_restantes - 1, 'saldo', e.saldo);
    end if;

    if e.saldo < 5000 then
        return jsonb_build_object('ok', false, 'motivo', 'saldo-insuficiente',
                                  'saldo', e.saldo);
    end if;

    update public.dex_estado
       set saldo = saldo - 5000, atualizado_em = now()
     where user_id = v_user;
    return jsonb_build_object('ok', true, 'gratis', false,
        'restantes', 0, 'saldo', e.saldo - 5000);
end;
$$;


-- reciclar cópias excedentes: o que passa do necessário pra
-- levar a carta ao nível 5 vira moeda (25% do preço do booster
-- da raridade / 6 cartas). Cartas e cópias de evolução intactas.
create or replace function public.reciclar_excedentes()
returns jsonb
language plpgsql security definer set search_path = public
as $$
declare
    v_user uuid := auth.uid();
    e public.dex_estado%rowtype;
    r record;
    v_necessarias int;
    v_excedente int;
    v_copias int;
    v_ganho numeric := 0;
    v_total_copias int := 0;
    v_qtd int;
begin
    if v_user is null then
        return jsonb_build_object('ok', false, 'motivo', 'sem-sessao');
    end if;
    perform public.dex_garantir_estado(v_user);
    perform public.dex_reconciliar_trocas_interno(v_user);
    perform public.dex_coletar_renda_interno(v_user);
    select * into e from public.dex_estado where user_id = v_user for update;

    for r in
        select c.numero, c.raridade, cfg.preco, cfg.custo_evolucao
          from public.dex_catalogo c
          join public.dex_raridades cfg on cfg.id = c.raridade
         where c.numero = any (e.possuidas)
    loop
        v_copias := coalesce((e.copias ->> r.numero::text)::int, 0);
        select coalesce(sum(custo), 0) into v_necessarias
          from unnest(r.custo_evolucao[
              least(5, greatest(1,
                  coalesce((e.niveis_cartas ->> r.numero::text)::int, 1))):4]
          ) as custo;
        v_excedente := v_copias - v_necessarias;
        if v_excedente > 0 then
            v_total_copias := v_total_copias + v_excedente;
            v_ganho := v_ganho + v_excedente
                * greatest(1, floor(r.preco / 6.0 * 0.25));
            e.copias := jsonb_set(e.copias, array[r.numero::text],
                                  to_jsonb(v_copias - v_excedente), true);
            update public.colecao_cartas
               set quantidade = greatest(1, quantidade - v_excedente)
             where user_id = v_user and carta_numero = r.numero
            returning quantidade into v_qtd;
            if v_qtd is not null then
                insert into public.dex_colecao_esperada
                    (user_id, carta_numero, quantidade)
                values (v_user, r.numero, v_qtd)
                on conflict (user_id, carta_numero)
                do update set quantidade = excluded.quantidade;
            end if;
        end if;
    end loop;

    update public.dex_estado
       set copias = e.copias, saldo = saldo + v_ganho,
           atualizado_em = now()
     where user_id = v_user;

    return jsonb_build_object(
        'ok', true, 'copias_recicladas', v_total_copias,
        'ganho', v_ganho, 'estado', public.dex_estado_json(v_user));
end;
$$;

revoke execute on function public.obter_estado_jogo(), public.coletar_renda(),
    public.comprar_booster(int), public.comprar_upgrade(text),
    public.evoluir_carta(int), public.salvar_preferencias(jsonb, jsonb),
    public.reciclar_excedentes(),
    public.cobrar_mudanca_nick()
    from public, anon;
grant execute on function public.obter_estado_jogo(), public.coletar_renda(),
    public.comprar_booster(int), public.comprar_upgrade(text),
    public.evoluir_carta(int), public.salvar_preferencias(jsonb, jsonb),
    public.reciclar_excedentes(),
    public.cobrar_mudanca_nick()
    to authenticated;

-- ============================================================
-- MIGRAÇÃO ÚNICA dos saves antigos (jogador_saves -> dex_estado)
-- Roda uma vez: quem já tem dex_estado não é sobrescrito.
-- O bloco se adapta aos tipos reais das colunas antigas
-- (possuidas/deck podem ser int[] ou jsonb no seu projeto).
-- ============================================================

do $$
declare
    v_tipo_possuidas text;
    v_tipo_deck text;
    v_expr_possuidas text;
    v_expr_deck text;
    v_tem_nick boolean;
    v_tem_niveis_cartas boolean;
    v_expr_copias text;
    v_expr_conta text;
    v_expr_identidade text;
begin
    if to_regclass('public.jogador_saves') is null then
        raise notice 'jogador_saves não existe: nada para migrar';
        return;
    end if;

    select data_type into v_tipo_possuidas from information_schema.columns
     where table_schema = 'public' and table_name = 'jogador_saves'
       and column_name = 'possuidas';
    select data_type into v_tipo_deck from information_schema.columns
     where table_schema = 'public' and table_name = 'jogador_saves'
       and column_name = 'deck';
    select exists (select 1 from information_schema.columns
     where table_schema = 'public' and table_name = 'jogador_saves'
       and column_name = 'mudancasNickRestantes') into v_tem_nick;
    select exists (select 1 from information_schema.columns
     where table_schema = 'public' and table_name = 'jogador_saves'
       and column_name = 'niveisCartas') into v_tem_niveis_cartas;

    -- Colunas opcionais: no projeto real (conferido em 2026-12-20)
    -- jogador_saves só tem user_id/versao/saldo/niveis/possuidas/
    -- deck/amigos/updated_at; copias/conta/identidade podem não
    -- existir e aí entram os padrões (copias vêm depois da
    -- reconciliação com colecao_cartas no primeiro login).
    select case when exists (select 1 from information_schema.columns
     where table_schema = 'public' and table_name = 'jogador_saves'
       and column_name = 'copias')
        then 'coalesce(s.copias::jsonb, ''{}''::jsonb)'
        else '''{}''::jsonb' end into v_expr_copias;
    select case when exists (select 1 from information_schema.columns
     where table_schema = 'public' and table_name = 'jogador_saves'
       and column_name = 'conta')
        then 'coalesce(s.conta::jsonb, ''{"nivel": 1, "xp": 0}''::jsonb)'
        else '''{"nivel": 1, "xp": 0}''::jsonb' end into v_expr_conta;
    select case when exists (select 1 from information_schema.columns
     where table_schema = 'public' and table_name = 'jogador_saves'
       and column_name = 'identidade')
        then 'coalesce(s.identidade::jsonb, ''{}''::jsonb)'
        else '''{}''::jsonb' end into v_expr_identidade;

    v_expr_possuidas := case when v_tipo_possuidas = 'ARRAY'
        then 'coalesce(s.possuidas, ''{}''::int[])'
        else 'coalesce((select array_agg(x::int) from jsonb_array_elements_text(s.possuidas::jsonb) as x), ''{}''::int[])' end;
    v_expr_deck := case when v_tipo_deck = 'ARRAY'
        then 'coalesce(s.deck, ''{}''::int[])'
        else 'coalesce((select array_agg(x::int) from jsonb_array_elements_text(s.deck::jsonb) as x), ''{}''::int[])' end;

    execute format($q$
        insert into public.dex_estado
            (user_id, saldo, niveis, possuidas, deck, copias,
             niveis_cartas, conta, identidade, mudancas_nick_restantes)
        select s.user_id,
               greatest(0, coalesce(s.saldo, 2500)),
               coalesce(s.niveis::jsonb, '{"comum": 1}'::jsonb),
               %s,
               %s,
               %s,
               %s,
               %s,
               %s,
               %s
          from public.jogador_saves s
          join auth.users u on u.id = s.user_id
        on conflict (user_id) do nothing
    $q$, v_expr_possuidas, v_expr_deck, v_expr_copias,
         case when v_tem_niveis_cartas
              then 'coalesce(s."niveisCartas"::jsonb, ''{}''::jsonb)'
              else '''{}''::jsonb' end,
         v_expr_conta, v_expr_identidade,
         case when v_tem_nick
              then 'coalesce(s."mudancasNickRestantes", 2)'
              else '2' end);

    raise notice 'migração jogador_saves -> dex_estado concluída';
end;
$$;
