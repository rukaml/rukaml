# Управление сборщиком мусора OCaml 4.14 из чужого (не-OCaml) компилятора

Цель: скопировать C-источники GC OCaml **4.14.2** в AMD64-рантайм rukaml и
управлять ими из генерируемого rukaml кода. Один поток, без финализаторов,
без кастомных блоков, без слабых ссылок/эфемеронов, без трассировок стека.

Анализируемое дерево исходников: `/home/kakadu/asp/ocaml-4.14.2/` (проверено,
`VERSION` = 4.14.2). Все пути ниже относительны к этому дереву, если не
указано иное.

---

## 0. Исправления исходных допущений

Несколько имён из исходного задания относятся к **другим** версиям OCaml и в
4.14 **не существуют**. Не ищите их:

| Допущение | Реальность в 4.14 |
|---|---|
| GC живёт в `runtime/gc/` | **Расплощён.** Директории `runtime/gc/` нет. Каждый GC-файл `.c` лежит прямо в `runtime/`. (Разделение `runtime/gc/` — реорганизация 5.x.) |
| `caml_root_scan` | Не существует. Это API 5.x. Хук 4.14 — `caml_scan_roots_hook`, объявлен в `runtime/roots_nat.c:36` и вызывается в `roots_nat.c:346` (minor) и `roots_nat.c:450` (major). |
| `asmroots.c` | Не существует. Удалён в 4.12, когда появился механизм frame-descriptor. Поиск корней теперь — `runtime/roots_nat.c` + таблица `frame_descr` в `runtime/caml/stack.h`. |
| `savelocalroot.c` | Не существует. Локальные C-корни — чистые макросы в `runtime/caml/memory.h:253-469`, которые кладут `struct caml__roots_block` на `Caml_state->local_roots`. |

Авторитетный список того, что компилируется для нативного кода, —
`runtime/Makefile:31-38` (`NATIVE_C_SOURCES`).

---

## 1. Инвентарь файлов (назначение каждого GC-источника)

### Ядро GC (сам сборщик)

| Файл | Назначение |
|---|---|
| `runtime/memory.c` | Бухгалтерия major-heap, **таблица страниц** (классификация адресов), major-аллокация `caml_alloc_shr_aux` (`memory.c:463`), **write barrier** `caml_modify` (`memory.c:617`) / `caml_initialize` (`memory.c:597`), аллокатор `caml_stat_*`. |
| `runtime/major_gc.c` | Инкрементный **mark-and-sweep** major GC. `caml_darken` (`major_gc.c:278`), `caml_major_collection_slice` (`major_gc.c:938`), `caml_init_major_heap` (`major_gc.c:1219`), mark stack, sweep, глобальные `caml_gc_phase`/`caml_gc_sweep_hp`. |
| `runtime/minor_gc.c` | **Копирующий поколенческий** minor GC. `caml_oldify_one` (`minor_gc.c:189`), `caml_empty_minor_heap` (`minor_gc.c:354`), `caml_gc_dispatch` (`minor_gc.c:461`), `caml_set_minor_heap_size` (`minor_gc.c:139`), `caml_alloc_small_dispatch` (`minor_gc.c:508`), `caml_check_urgent_gc` (`minor_gc.c:571`). |
| `runtime/freelist.c` | **Свободный список** major-heap (слияние + политики аллокации: best-fit/worst-fit/fit-first). `caml_fl_allocate`, `caml_fl_add_blocks`, `caml_make_free_blocks`, `caml_fl_init_merge`, `caml_set_allocation_policy` (`freelist.c:1799`). |
| `runtime/compact.c` | Опциональная **компакция кучи**. `caml_compact_heap` (`compact.c:381`), `caml_compact_heap_maybe` (`compact.c:466`). Работает только когда политика аллокации её запрашивает. |
| `runtime/gc_ctrl.c` | **Управление GC и настройка**. `caml_init_gc` (`gc_ctrl.c:678`), `caml_percent_free`, `caml_major_window`, геттеры статистики. |
| `runtime/alloc.c` | Точки входа аллокации на уровне C: `caml_alloc` (`alloc.c:35`), `caml_alloc_small` (`alloc.c:61`), `caml_alloc_tuple`, строки и т.д. |
| `runtime/domain.c` | Экземпляр структуры состояния домена. Глобальный `Caml_state` (`domain.c:22`), `caml_init_domain` (`domain.c:24`). |
| `runtime/misc.c` | Самодостаточные утилиты: `caml_gc_message`, `caml_fatal_error`, хуки тайминга, `caml_umul_overflow`. |

### Поиск корней (часть, которую должен удовлетворить чужой компилятор)

| Файл | Назначение |
|---|---|
| `runtime/roots_nat.c` | **Нативный поиск корней.** Хеш-таблица frame-descriptor (`roots_nat.c:102-176`), обход стека при minor-сборе `caml_oldify_local_roots` (`roots_nat.c:249-347`), major-обход `caml_do_roots` (`roots_nat.c:405-452`) / `caml_do_local_roots_nat` (`roots_nat.c:454-518`), `caml_scan_roots_hook` (`roots_nat.c:36`). |
| `runtime/globroots.c` | **Глобальные C-корни**, регистрируемые из C. На базе skiplist. `caml_register_global_root` (`globroots.c:71`), `caml_scan_global_roots` (`globroots.c:167`), `caml_scan_global_young_roots` (`globroots.c:176`). |
| `runtime/skiplist.c` | Структура данных skip-list, используемая `globroots.c` и `major_gc.c`. Самодостаточна. |

### Сигналы / plumbing запуска GC

| Файл | Назначение |
|---|---|
| `runtime/signals.c` | Машинерия отложенных действий, в которую обращается GC: `caml_process_pending_actions` (`signals.c:329`), `caml_do_pending_actions_exn` (`signals.c:260`), `caml_record_signal` (`signals.c:129`), `caml_update_young_limit` (`signals.c:230`), `caml_request_major_slice`/`caml_request_minor_gc` (`signals.c:248/254`), блокирующие секции. |
| `runtime/signals_nat.c` | Нативная обработка сигналов. **`caml_garbage_collection`** (`signals_nat.c:61`) — настоящая C-точка входа, в которую прыгает ассемблер; `segv_handler` (`signals_nat.c:198`); `caml_init_signals` (`signals_nat.c:261`). |
| `runtime/fail_nat.c` | Вызов исключений/ошибок: `caml_raise` (`fail_nat.c:63`), `caml_raise_out_of_memory` (`fail_nat.c:150`), `caml_invalid_argument` (`fail_nat.c:140`), `caml_raise_if_exception` (`fail_nat.c:188`), `caml_failwith`. |

### Запуск / вход

| Файл | Назначение |
|---|---|
| `runtime/startup_nat.c` | `caml_startup_common` (`startup_nat.c:106`) — упорядоченная последовательность инициализации; `init_static` (`startup_nat.c:54`); `caml_main` (`startup_nat.c:177`). |
| `runtime/startup_aux.c` | `caml_startup_aux` (`startup_aux.c:149`), `caml_parse_ocamlrunparam` (`startup_aux.c:103`), `caml_init_atom_table` (`startup_aux.c:40`), глобальные `caml_init_*` параметры GC (`startup_aux.c:73-83`). |
| `runtime/main.c` | Тонкая обёртка над `caml_main`. |
| `runtime/amd64.S` | **Ассемблерный контракт.** `caml_call_gc` (`amd64.S:315`), `caml_alloc1/2/3/N` (`amd64.S:413-446`), `caml_c_call` (`amd64.S:450`), `caml_start_program` (`amd64.S:474`), `caml_raise_exn`/`caml_raise_exception` (`amd64.S:524/557`), `caml_stack_overflow` (`amd64.S:602`), `caml_callback*_asm` (`amd64.S:613+`), собственный `caml_system__frametable` рантайма (`amd64.S:666`). |

### Модули опций (можно заглушить для этой конфигурации)

| Файл | Опция | Можно заглушить? |
|---|---|---|
| `runtime/finalise.c` | Финализаторы | Да — но ядро GC вызывает `caml_final_*` безусловно, поэтому нужен настоящий файл или заглушки ~7 символов. |
| `runtime/weak.c` | Слабые ссылки / эфемероны | Да — то же замечание; `caml_ephe_*` вызывается безусловно. |
| `runtime/custom.c` | Кастомные блоки | Да — нужны `caml_custom_*` + `caml_init_custom_operations`. |
| `runtime/backtrace.c`, `runtime/backtrace_nat.c` | Трассировки стека | В основном — `caml_stash_backtrace` вызывается из `amd64.S` **только когда** `Caml_state->backtrace_active != 0`. Держите его 0, и нужна лишь заглушка на линковку. |
| `runtime/memprof.c` | Профилировщик памяти | **Сложно** — не управляется макросом компиляции. Глобальная `caml_memprof_young_trigger` (`memprof.c:174`) читается в `signals.c:239`, а ~10 функций `caml_memprof_*` вызываются безусловно. Нужен настоящий файл или все заглушки + глобальная переменная. |
| `runtime/eventlog.c` | Журнал событий | **Чисто отключается** — каждый макрос `CAML_EV_*` — no-op, если не определён `CAML_INSTR` (`caml/eventlog.h:115-128`). Не определяйте `CAML_INSTR`; файл не нужен. |
| `runtime/instrtrace.c` | Трассировка инструкций | Только при `CAML_INSTR`; не нужен. |

### Поддерживающие (нужны для линковки рабочей программы, не логика GC)

`codefrag.c` (реестр фрагментов кода, используется `init_static` и
`segv_handler`), `callback.c` (`caml_callback_exn`, используется диспетчером
сигналов в `signals.c`), `printexc.c` (`caml_fatal_uncaught_exception`),
`sys.c` (`caml_sys_init`), `unix.c` (`caml_executable_name`,
`caml_search_exe_in_path`), `parsing.c` (`caml_parser_trace`),
`floats.c`/`str.c`/`array.c` (используются геттерами в `gc_ctrl.c`).

### Заголовки, которые нужно скопировать (в `runtime/caml/`)

`mlvalues.h` (значения/заголовки/теги), `gc.h` (цвета, `Make_header`),
`memory.h` (макросы аллокации, `caml__roots_block`, `CAMLparam`/`CAMLlocal`),
`stack.h` (`frame_descr`, `Hash_retaddr`, `Saved_return_address`,
`Callback_link`, extern'ы `caml_globals`/`caml_frametable`), `domain_state.h` +
`domain_state.tbl` (структура `Caml_state`), `config.h` (все размерные
константы), `roots.h` (`scanning_action`), `globroots.h`, `freelist.h`,
`major_gc.h`, `minor_gc.h`, `address_class.h` (`Is_young`/`Is_in_heap`/
`Classify_addr`), `signals.h`, `signals_machdep.h`, `fail.h`, `misc.h`,
`osdeps.h`, `memprof.h`, `eventlog.h`, плюс сгенерированные при configure
`m.h`, `s.h`, `version.h`.

---

## 2. Минимальный набор файлов + внешние зависимости по файлам

### 2a. Несущий набор (копировать дословно)

```
memory.c  major_gc.c  minor_gc.c  freelist.c  compact.c  gc_ctrl.c
alloc.c   roots_nat.c globroots.c skiplist.c  domain.c   misc.c
signals.c signals_nat.c fail_nat.c startup_aux.c startup_nat.c
amd64.S
```

### 2b. Модули опций — настоящий файл или заглушка

Для действительно минимального сборки можно выбросить `finalise.c`,
`weak.c`, `custom.c`, `backtrace*.c`, `memprof.c` **только если** вы также
поставите заменяющие символы, потому что несущие файлы ссылаются на них
безусловно. Самый дешёвый корректный вариант — **поставить настоящие файлы**
(они маленькие и самодостаточные); самый дешёвый *минимальный* вариант —
заглушить точные символы, перечисленные ниже.

Внешние символы, которые нужны каждому несущему файлу **вне** ядра:

- **memory.c** → `freelist.c` (`caml_fl_allocate`, `caml_fl_add_blocks`);
  `major_gc.c` (`caml_percent_free`, `caml_request_major_slice`,
  `caml_gc_phase`, `caml_gc_sweep_hp`, `caml_heap_start`,
  `caml_allocated_words`, `caml_dependent_size/allocated`,
  `caml_extra_heap_resources`, `caml_clip_heap_chunk_wsz`,
  `caml_gc_message`, `caml_darken`); `minor_gc.c` (`add_to_ref_table`);
  `fail_nat.c` (`caml_raise_out_of_memory`); `misc.c` (`caml_fatal_error`,
  `caml_umul_overflow`); **`memprof.c` (`caml_memprof_track_alloc_shr`)**;
  `domain.c` (`Caml_state`). *Определяет* `caml_stat_*`,
  `caml_page_table_*`, `caml_alloc_shr_*`, `caml_modify`.

- **major_gc.c** → `freelist.c` (`caml_fl_init_merge`, `caml_fl_merge_block`,
  `caml_fl_merge`, `caml_fl_cur_wsz`, `caml_make_free_blocks`);
  `compact.c` (`caml_compact_heap_maybe`);
  **`finalise.c` (`caml_final_update_mark_phase`, `caml_final_clean_phase`)**;
  **`weak.c` (`caml_ephe_clean`, `caml_ephe_list_head`)**;
  **`memprof.c` (`caml_memprof_update_clean_phase`)**;
  `roots_nat.c` (`caml_darken_all_roots_start/slice`,
  `caml_incremental_roots_count`); `gc_ctrl.c` (`caml_request_minor_gc`);
  `skiplist.c`; `misc.c` (`caml_prefetch`, `caml_gc_message`); `domain.c`.

- **minor_gc.c** → `roots_nat.c` (`caml_oldify_local_roots`);
  **`finalise.c` (`caml_final_update_minor_roots`, `caml_final_empty_young`)**;
  **`memprof.c` (`caml_memprof_minor_update`,
  `caml_memprof_renew_minor_sample`, `caml_memprof_track_young`,
  `caml_memprof_young_trigger`)**; `memory.c` (`caml_adjust_gc_speed`,
  `caml_page_table_*`); `major_gc.c` (`caml_major_collection_slice`,
  `caml_allocated_words`, `caml_gc_clock`); `signals.c`
  (`caml_do_pending_actions_exn`, `caml_raise_if_exception`);
  `fail_nat.c` (`caml_raise_out_of_memory`); **`weak.c` (`caml_ephe_none`)**;
  `domain.c`.

- **roots_nat.c** → `minor_gc.c` (`caml_oldify_one`); `major_gc.c`
  (`caml_darken`); `globroots.c` (`caml_scan_global_roots`,
  `caml_scan_global_young_roots`);
  **`finalise.c` (`caml_final_oldify_young_roots`, `caml_final_do_roots`)**;
  **`memprof.c` (`caml_memprof_oldify_young_roots`, `caml_memprof_do_roots`)**;
  `memory.c` (`caml_stat_*`); `domain.c`;
  **`amd64.S`/данные компилятора (`caml_globals`, `caml_frametable`)**.

- **gc_ctrl.c** → `compact.c` (`caml_compact_heap`); `freelist.c`
  (`caml_fl_cur_wsz`, `caml_set_allocation_policy`); `signals.c`
  (`caml_process_pending_actions`); `fail_nat.c` (`caml_invalid_argument`);
  `alloc.c`/`floats.c` (`caml_copy_double`, `caml_alloc_tuple`,
  `caml_alloc_sprintf`); **`custom.c` (`caml_custom_*`)**;
  `instrtrace.c` (`caml_trace_level` — определён в `startup_aux.c:85`);
  `parsing.c` (`caml_parser_trace`).

- **signals.c** → `minor_gc.c` (`caml_check_urgent_gc`);
  **`memprof.c` (`caml_memprof_handle_postponed_exn`,
  `caml_memprof_young_trigger`)**; **`finalise.c`
  (`caml_final_do_calls_exn`)**; `callback.c` (`caml_callback_exn`); `domain.c`.

- **signals_nat.c** → `signals.c` (`caml_process_pending_actions`,
  `caml_record_signal`); `minor_gc.c` (`caml_alloc_small_dispatch`);
  `codefrag.c` (`caml_find_code_fragment_by_pc`); `fail_nat.c`
  (`caml_raise_stack_overflow`).

- **fail_nat.c** → `amd64.S` (`caml_raise`, `caml_raise_exception`);
  `printexc.c` (`caml_fatal_uncaught_exception`); `domain.c`.

- **startup_nat.c** → `domain.c` (`caml_init_domain`); `startup_aux.c`
  (`caml_startup_aux`, `caml_parse_ocamlrunparam`); `roots_nat.c`
  (`caml_init_frame_descriptors`); `gc_ctrl.c` (`caml_init_gc`); `signals.c`
  (`caml_init_signals`); **`backtrace.c` (`caml_init_backtrace`)**;
  **`custom.c` (`caml_init_custom_operations`)**; `codefrag.c`
  (`caml_register_code_fragment`); `sys.c` (`caml_sys_init`); `unix.c`
  (`caml_executable_name`, `caml_search_exe_in_path`); `printexc.c`
  (`caml_fatal_uncaught_exception`); `amd64.S` (`caml_start_program`).

- **startup_aux.c** → `memory.c` (`caml_stat_alloc_aligned_noexc`,
  `caml_page_table_add`); **`backtrace.c` (`caml_record_backtraces`)**;
  `parsing.c` (`caml_parser_trace`).

- **alloc.c** → `memory.c` (`caml_alloc_shr`); `minor_gc.c` (через макрос
  `Alloc_small` → `caml_alloc_small_dispatch`); **`finalise.c`
  (`caml_alloc_final`)** — только если вы сохраняете `caml_alloc_final`.

- **globroots.c** → `skiplist.c`. **freelist.c**, **compact.c**,
  **skiplist.c**, **misc.c**, **domain.c** → самодостаточны (domain.c нужны
  `caml_stat_alloc_noexc` из memory.c и `caml_alloc_minor_tables` из
  minor_gc.c).

- **amd64.S** → `signals_nat.c` (`caml_garbage_collection`);
  **`backtrace_nat.c` (`caml_stash_backtrace`)**; включает
  `caml/domain_state.tbl` для смещений полей. *Определяет* все точки входа
  ассемблера.

### 2c. Поверхность заглушек, если выбросить модули опций

Если вы хотите наименьший возможный набор объектных файлов, вот точные
символы, которые тогда должны предоставить вы сами (сгруппированы по файлу,
который их определял бы):

- из `finalise.c`: `caml_final_update_mark_phase`, `caml_final_clean_phase`,
  `caml_final_update_minor_roots`, `caml_final_empty_young`,
  `caml_final_oldify_young_roots`, `caml_final_do_roots`,
  `caml_final_do_calls_exn`, `caml_alloc_final`.
- из `weak.c`: `caml_ephe_clean`, `caml_ephe_list_head`, `caml_ephe_none`.
- из `custom.c`: `caml_init_custom_operations`, `caml_custom_finalize` (и
  всё, на что ссылаются `gc_ctrl.c`/`minor_gc.c`).
- из `backtrace.c`/`backtrace_nat.c`: `caml_init_backtrace`,
  `caml_record_backtraces`, `caml_stash_backtrace`.
- из `memprof.c`: `caml_memprof_track_alloc_shr`,
  `caml_memprof_update_clean_phase`, `caml_memprof_minor_update`,
  `caml_memprof_renew_minor_sample`, `caml_memprof_track_young`,
  `caml_memprof_oldify_young_roots`, `caml_memprof_do_roots`,
  `caml_memprof_handle_postponed_exn`, **и глобальная
  `value *caml_memprof_young_trigger`** (должна инициализироваться в
  `Caml_state->young_alloc_start` после настройки minor-heap, поскольку
  `signals.c:239` сравнивается с ней).

> Рекомендация: поставлять настоящие `finalise.c`, `weak.c`, `custom.c`,
> `backtrace*.c`, `memprof.c` дешевле, чем правильно заглушить их, и они
> инертны, когда не используются. Только `eventlog.c`/`instrtrace.c`
> чисто исключаются простым неопределением `CAML_INSTR`.

---

## 3. Нативный поиск корней — точный механизм и контракт чужого компилятора

Это суть. Поиск корней в нативном коде OCaml 4.14 **полностью статический и
таблично-управляемый**: GC никогда эвристически не инспектирует регистры или
фреймы стека. Всё, что ему нужно, находится (а) в `Caml_state`, (б) в
**дескрипторах фреймов** на функцию или (в) в **таблицах глобальных корней**.
Чужой компилятор должен производить все три.

### 3.1 Четыре класса корней, которые сканирует GC

Из `caml_oldify_local_roots` (`roots_nat.c:249-347`, minor) и
`caml_do_roots` (`roots_nat.c:405-452`, major), в порядке:

1. **Статические глобальные корни** — `caml_globals[]` (генерируемые
   компилятором, §3.4).
2. **Динамические глобальные корни** — `caml_dyn_globals` (от
   `caml_register_dyn_global`, используется dynlink; можно оставить пустым).
3. **Стек OCaml + локальные C-корни** — обход через дескрипторы фреймов
   (§3.2), плюс связный список `Caml_state->local_roots` (§3.3).
4. **Глобальные C-корни** — `caml_scan_global_roots` /
   `caml_scan_global_young_roots` (skiplist'ы, заполненные
   `caml_register_global_root`, `globroots.c:71`).
5. Корни финализаторов, корни memprof и `caml_scan_roots_hook`
   (`roots_nat.c:346/450`) — во всех конфигурациях no-op, кроме хука, который
   можно установить для регистрации дополнительных корней.

### 3.2 Обход стека через дескрипторы фреймов (часть, которую вы должны генерировать)

GC обходит C/OCaml-стек **вверх** от `Caml_state->bottom_of_stack`, по одному
фрейму за раз, используя хеш-таблицу `frame_descr`.

Обход (`roots_nat.c:289-329`, minor; идентичная логика в
`caml_do_local_roots_nat` на `roots_nat.c:471-508`):

```c
sp      = Caml_state->bottom_of_stack;
retaddr = Caml_state->last_return_address;
regs    = Caml_state->gc_regs;
while (1) {
  d = lookup(caml_frame_descriptors, retaddr);      // Hash_retaddr, линейное пробирование
  if (d->frame_size != 0xFFFF) {
    for (p = d->live_ofs, n = d->num_live; n > 0; n--, p++) {
      ofs = *p;
      root = (ofs & 1) ? regs + (ofs >> 1)   // НЕЧЁТНОЕ  -> корень в регистре
                       : (value *)(sp + ofs); // ЧЁТНОЕ  -> корень в стеке
      scan(root);
    }
    sp      += (d->frame_size & 0xFFFC);        // перейти к фрейму вызывающего
    retaddr = Saved_return_address(sp);          // = *(intnat*)(sp - 8) на amd64
  } else {
    // 0xFFFF == "верх чанка стека ML-callback": следовать по callback-ссылке
    ctx = Callback_link(sp);                     // = (caml_context*)(sp + 16)
    sp = ctx->bottom_of_stack; retaddr = ctx->last_retaddr; regs = ctx->gc_regs;
    if (sp == NULL) break;
  }
}
```

Ключевые определения (`runtime/caml/stack.h`):

- Структура `frame_descr` — `stack.h:88-103`:
  ```c
  typedef struct {
    uintnat retaddr;            // адрес возврата, к которому применим дескриптор
    unsigned short frame_size;  // младшие 2 бита = флаги; & 0xFFFC = размер в байтах
    unsigned short num_live;
    unsigned short live_ofs[1]; // num_live записей, см. кодировку ниже
    /* опционально, если frame_size & 2: unsigned char num_allocs; alloc_lengths[] */
    /* опционально, если frame_size & 1: uint32_t debug_info_offset[] */
  } frame_descr;
  ```
- `Hash_retaddr(addr)` = `((uintnat)(addr) >> 3) & caml_frame_descriptors_mask`
  (`stack.h:119-120`). Поиск — открытая адресация с линейным пробированием
  (`roots_nat.c:292-297`).
- `Saved_return_address(sp)` = `*(intnat*)((sp) - 8)` на amd64 (`stack.h:64`).
- `Callback_link(sp)` = `(struct caml_context*)((sp) + 16)` на amd64
  (`stack.h:65`). `struct caml_context` — `{ char *bottom_of_stack;
  uintnat last_retaddr; value *gc_regs; }` (`stack.h:80-84`).
- `frame_size == 0xFFFF` — sentinel, помечающий верх чанка стека ML-callback;
  тогда GC переходит к следующему чанку по callback-ссылке.

**Кодировка live-offset** (`roots_nat.c:300-308`): каждое `live_ofs[i]` —
16-битное значение.
- **Чётное** `ofs` → корень — **слот стека** по адресу `sp + ofs` (байтовый
  сдвиг от `sp` текущего фрейма).
- **Нечётное** `ofs` → корень — **регистр** `gc_regs[ofs >> 1]`.

**Порядок регистров `gc_regs`** (amd64). `caml_call_gc` (`amd64.S:334-346`)
сохраняет регистры так, что `gc_regs[i]` равен i-й записи массива
`int_reg_name` бэкенда (`asmcomp/amd64/proc.ml:82-85`):

```
индекс:  0     1     2     3     4     5     6    7    8     9    10    11    12
регистр: rax   rbx   rdi   rsi   rdx   rcx   r8   r9   r12   r13   r10   r11   rbp
```

Так что живой корень, например, в `%r12`, записывается как
`live_ofs = (8 << 1) | 1 = 17`.

**Семантика frame_size.** `frame_size & 0xFFFC` — байтовое расстояние от `sp`
текущего фрейма (адрес сразу ниже сохранённого адреса возврата *вызывающего*)
до `sp` вызывающего. Конкретно, если адрес возврата для этого фрейма находится
по адресу `sp - 8`, то после `sp += frame_size & 0xFFFC` `sp` указывает сразу
ниже *следующего* (вызывающего) сохранённого адреса возврата, и
`Saved_return_address(sp)` восстанавливает адрес возврата вызывающего.
Компилятор вычисляет это как `frame_size env` в `asmcomp/amd64/emit.mlp:71-79`
(включает 8 байт адреса возврата, выравнивание до 16).

**Как строится таблица.** Каждая единица компиляции генерирует блок данных
`frametable`: ведущий `intnat` — счётчик, затем конкатенированные
`frame_descr` (`asmcomp/amd64/emit.mlp:993-1025`, раскладка в
`asmcomp/emitaux.ml:192-236`). Главный массив `caml_frametable[]` (завершён
нулём, массив указателей на `frametable` каждой единицы) генерируется в
`asmcomp/cmm_helpers.ml:2638`. При запуске `caml_init_frame_descriptors`
(`roots_nat.c:165-171`) читает `caml_frametable[i]` для всех `i`, а
`fill_hashtable` (`roots_nat.c:102-122`) хеширует каждый дескриптор в
`caml_frame_descriptors`.

> **Что должен генерировать полностью соответствующий чужой компилятор на
> каждую функцию**, которая может аллоцировать (т.е. каждую функцию, вызывающую
> `caml_alloc*` / `caml_call_gc` / любой аллоцирующий примитив). Фактическая
> реализация rukaml отклоняется от пунктов 3 и 4 (грубые дескрипторы только
> для стека + нулём инициализированные слоты) — см. §7.3 и §7.4:
> 1. `frame_descr`, чей `retaddr` — **адрес возврата в вызывающий**, который
>    помещается при входе в эту функцию (адрес, который GC увидит в
>    `last_return_address` / на стеке). На практике это адрес точки возврата
>    типа `ret` / следующей инструкции после вызова, как записывает OCaml-бэкенд
>    (`record_frame_descr ~label:lbl` в `asmcomp/amd64/emit.mlp:245`).
> 2. `frame_size` = расстояние до фрейма вызывающего, выровненное до 16
>    (включая 8 байт адреса возврата).
> 3. `num_live` + `live_ofs[]`, перечисляющие **каждое** живое OCaml-значение в
>    этой точке: слоты стека — чётными байтовыми сдвигами от `sp`, живые
>    регистры — `(reg_index << 1) | 1`.
> 4. Если функция выполняет **комбинированную аллокацию** (Comballoc),
>    установите `frame_size |= 2` и добавьте `num_allocs` + `alloc_lengths[]`
>    (`emitaux.ml:217-225`); `caml_garbage_collection` читает их
>    (`signals_nat.c:80-97`). Для компилятора с одной аллокацией на сайт можно
>    оставить `frame_size & 2 == 0` и генерировать один вызов вида
>    `caml_allocN`.
> 5. Добавить все дескрипторы в `frametable` модуля и зарегистрировать адрес
>    этой таблицы в `caml_frametable[]`.

### 3.3 Локальные C-корни (для C-кода, держащего `value`)

C-функции, сохраняющие OCaml-значения через точки аллокации, используют
макросы `CAMLparam`/`CAMLlocal`/`CAMLreturn` (`caml/memory.h:294-469`). Они
кладут `struct caml__roots_block` (`memory.h:253-258`) на односвязный список
`Caml_state->local_roots`; GC сканирует этот список в `roots_nat.c:331-338`
(minor) и `roots_nat.c:509-517` (major). Если генерируемый rukaml код — чистый
машинный код (без C-взаимодействия, держащего значения), этот список остаётся
пустым и его можно игнорировать. Если вы вызываете C-стабы, эти стабы должны
использовать макросы (или `caml_register_global_root`).

### 3.4 Статические глобальные корни (`caml_globals`)

`caml_globals[]` — завершённый нулём массив указателей, по одному на единицу
компиляции, на `gc_roots`-блок этой единицы (`asmcomp/cmm_helpers.ml:2617-2621`).
Каждый `gc_roots`-блок сам по себе — завершённый нулём массив **адресов
предварительно аллоцированных OCaml-блоков** (`cmm_helpers.ml:2766-2773`);
поля каждого такого блока — корни. Сканирование (`roots_nat.c:265-274`)
перебирает `caml_globals[i]` для `i <= caml_globals_inited`, затем поля
каждого блока.

`caml_globals_inited` (определён в `roots_nat.c:239`) инкрементируется
генерируемой компилятором точкой входа `caml_program` **после запуска
функции `entry` каждой единицы** (`cmm_helpers.ml:2580-2594`). Так GC узнаёт,
сколько единиц' статических корней уже живы.

> **Что должен генерировать rukaml:** массив `caml_globals[]` (завершён нулём),
> указывающий на `gc_roots`-массивы модуля с адресами предварительно
> аллоцированных блоков, marshaled-блоб `caml_globals_map[]` (нужен только
> dynlink — можно минимальный валидный marshal, если вы никогда не делаете
> dynlink), и счётчик `caml_globals_inited`, который ваша точка входа
> увеличивает по мере инициализации модулей. Если у rukaml нет изменяемых
> глобальных OCaml-значений, всё это может быть тривиально пустым
> (`caml_globals = {0}`).

### 3.5 Что сторона ассемблера хранит в `Caml_state` (вид GC на «сейчас»)

`caml_call_gc` (`amd64.S:315-411`) — trampoline, в который падает каждая
аллокация, когда `young_ptr` пересекает `young_limit`. При входе он записывает:

- `Caml_state->last_return_address = *(intnat*)rsp` — адрес возврата
  аллоцирующего фрейма (`amd64.S:319-320`).
- `Caml_state->bottom_of_stack = rsp + 8` (`amd64.S:321-322`).
- Строит массив `gc_regs` (13 целочисленных регистров, §3.2) и устанавливает
  `Caml_state->gc_regs = rsp` (`amd64.S:334-346`).
- Сохраняет `young_ptr` (`%r15`) и все 16 xmm-регистров, вызывает
  `caml_garbage_collection` (`signals_nat.c:61`), восстанавливает всё, `ret`.

`caml_garbage_collection` (`signals_nat.c:61-99`) ищет дескриптор фрейма для
`last_return_address` и либо (а) делает **poll** — `caml_process_pending_actions()`
— если `num_allocs == 0`, либо (б) выполняет аллокацию через
`caml_alloc_small_dispatch` (`signals_nat.c:96-97`).

`caml_c_call` (`amd64.S:450-470`) — trampoline OCaml→C: он снимает адрес
возврата в `last_return_address`, устанавливает `bottom_of_stack = rsp`,
сохраняет `young_ptr` и делает `jmp *%rax`. Так C-код, вошедший из OCaml,
сохраняет согласованность вида стека для GC.

---

## 4. Допущения о представлении значений / заголовков

GC жёстко полагается на представление в памяти (`runtime/caml/mlvalues.h`,
`runtime/caml/gc.h`):

### 4.1 Слова и immediates

- `value` — одно машинное слово (`intnat`, 8 байт на amd64).
- **Immediates нечётные**: `Val_int(x) = (x << 1) | 1`; `Int_val(v) = v >> 1`
  (арифметический сдвиг). `Is_int(v) = (v & 1)`. Любое чётное слово —
  **указатель** на блок (`Is_block`).
- Выравнивание: блоки выровнены по слову; GC решает `Is_young`/`Is_in_heap`
  по одному адресу через таблицу страниц (§4.4).

### 4.2 Раскладка заголовка блока (`mlvalues.h:91-114`)

Блок начинается с `header_t` (одно слово). На amd64 (64-бит):

```
биты 63..10 : wosize  (число слов полезной нагрузки, без заголовка)
биты  9..8  : color   (см. 4.3)
биты  7..0  : tag
```

`Make_header(wosize, tag, color)` (`gc.h:40-47`) упаковывает эти поля.
`Hd_val(v)` читает заголовок по адресу `v - 8`. `Whsize_wosize(n) = n + 1`
(слово заголовка включено).

### 4.3 Цвета (`gc.h:22-25`)

`Caml_white = 0`, `Caml_gray = 1`, `Caml_blue = 2`, `Caml_black = 3`, каждый
`<< 8` в заголовок. Major GC использует white→gray→black при маркировке
(`caml_darken`, `major_gc.c:278-313`); blue помечает блок, эвакуируемый
minor GC.

### 4.4 Теги (`mlvalues.h:198-365`)

GC ветвится по тегу, чтобы решить, сканировать ли поля:

- `No_scan_tag = 251` — непрозрачный, не сканировать (также
  `Abstract_tag = 251`).
- `Forward_tag = 250`, `Infix_tag = 249` — специальные (infix-указатели
  корректируются в `caml_darken`, `major_gc.c:287-291`).
- `Object_tag = 248`, `Closure_tag = 247`, `Lazy_tag = 246` — сканируются.
- `String_tag = 252`, `Double_tag = 253`, `Double_array_tag = 254`,
  `Custom_tag = 255` — не сканируются как значения.
- **Любой тег `< No_scan_tag` (т.е. ≤ 250) — «сканируемый» блок**, чьи поля —
  OCaml-значения; GC кладёт его на mark stack (`major_gc.c:303-305`) или
  oldify'ит его поля (`caml_oldify_one`, `minor_gc.c:189+`).

### 4.5 Раскладка замыканий (актуально, если rukaml генерирует замыкания)

Блок замыкания (`Closure_tag`) имеет `поле 0 = указатель на код`,
`поле 1 = closinfo` (арность в старших 8 битах + сдвиг окружения), затем
окружение. `caml_start_program`/`caml_callback*_asm` (`amd64.S:474-653`)
читают `поле 0` как указатель на код. Если rukaml не генерирует OCaml-замыкания
и вызывает C напрямую, это неважно, но любое значение с `Closure_tag`, которое
увидит GC, должно ему соответствовать.

### 4.6 Аллокация и write barrier

- Minor-аллокация — bump-указатель: `young_ptr -= whsize` в ассемблере
  (`caml_alloc1/2/3/N`, `amd64.S:413-446`); когда `young_ptr < young_limit`,
  переход в `caml_call_gc`. `caml_alloc_small` (`alloc.c:61`) / макрос
  `Alloc_small` (`memory.h:220-243`) — C-эквиваленты.
- Major-аллокация: `caml_alloc_shr_aux` (`memory.c:463-510`) берёт из
  свободного списка (`caml_fl_allocate`), расширяет кучу, если пусто, и
  окрашивает новый блок в black или white в зависимости от `caml_gc_phase`
  (`memory.c:482-490`).
- **Write barrier** `caml_modify` (`memory.c:617-658`): при записи значения в
  **поле major-heap** (1) если новое значение — молодой блок, добавить указатель
  на поле в remembered set (`add_to_ref_table`); (2) если фаза `Phase_mark` и
  старое значение было major-блоком, `caml_darken` старого значения.
  Записи генерируемого rukaml кода в поля major-heap **должны** идти через
  `caml_modify` (или воспроизводить эту логику), иначе GC потеряет отслежку
  указателей. Записи в поля minor-heap барьера не требуют.

### 4.7 Размерные константы (`caml/config.h`)

`Page_log = 12`, `Page_size = 4096` (`config.h:189-190`);
`Max_young_wosize = 256` (`config.h:204`) — наибольший блок, помещающийся в
minor-heap; `Minor_heap_min = 4096` слов, `Minor_heap_def = 262144` слов,
`Minor_heap_max = 1<<28` (`config.h:210-218`); `Heap_chunk_min = 15*Page_size`,
`Init_heap_def = 31*Page_size` (`config.h:223-232`); `Percent_free_def = 120`,
`Max_percent_free_def = 500`, `Major_window_def = 1` (`config.h:239-251`).
`Page_size` должен оставаться кратным `sizeof(value)`, а `Page_log` — в
диапазоне [8,20].

---

## 5. Точки входа и минимальная последовательность инициализации для голой C-программы

Каноническая упорядоченная последовательность — `caml_startup_common`
(`startup_nat.c:106-163`). Для голого C-хоста, управляющего GC самому,
минимальный поднабор таков:

```c
#include "caml/mlvalues.h"
#include "caml/memory.h"
#include "caml/stack.h"
#include "caml/gc_ctrl.h"
#include "caml/signals.h"
/* ... */

void rukaml_init_gc(void)
{
  /* 1. Выделить и обнулить состояние домена на процесс (Caml_state). */
  caml_init_domain();                       /* domain.c:24 */

  /* 2. (Опционально) учесть OCAMLRUNPARAM. Устанавливает caml_init_* глобальные. */
  caml_parse_ocamlrunparam();               /* startup_aux.c:103 */

  /* 3. Построить хеш-таблицу дескрипторов фреймов из caml_frametable[].
         ДОЛЖНО выполняться после того, как rukaml эмитировал/зарегистрировал
         свои frametable. */
  caml_init_frame_descriptors();            /* roots_nat.c:165 */

  /* 4. Установить top_of_stack, чтобы детекция переполнения стека имела верхнюю границу. */
  char tos;
  Caml_state->top_of_stack = &tos;          /* startup_nat.c:134 */

  /* 5. Инициализировать кучи: таблица страниц, minor-heap, major-heap. */
  caml_init_gc(caml_init_minor_heap_wsz, caml_init_heap_wsz,
               caml_init_heap_chunk_sz, caml_init_percent_free,
               caml_init_max_percent_free, caml_init_major_window,
               caml_init_custom_major_ratio, caml_init_custom_minor_ratio,
               caml_init_custom_minor_max_bsz, caml_init_policy);
                                          /* gc_ctrl.c:678 */

  /* 6. (Только если у вас есть статические сегменты данных, которые GC должен
         классифицировать) зарегистрировать их как In_static_data в таблице
         страниц, как делает init_static (startup_nat.c:54-88). Пропустить,
         если у rukaml нет статических OCaml-данных. */

  /* 7. Установить обработчики сигналов (SIGSEGV-детекция переполнения стека и т.д.). */
  caml_init_signals();                      /* signals_nat.c:261 */
}
```

Заметки по каждому шагу:

- **`caml_init_domain`** (`domain.c:24-94`) выделяет `Caml_state` и обнуляет
  каждое поле, включая `young_ptr = NULL`, `bottom_of_stack = NULL`,
  `last_return_address = 1`, `gc_regs = NULL`, `local_roots = NULL`,
  `backtrace_active = 0`. Вызывает `caml_alloc_minor_tables` (minor_gc.c:66),
  чтобы настроить ref/ephe/custom таблицы.
- **`caml_init_gc`** (`gc_ctrl.c:678-725`) делает, в порядке: клампит
  `major_size ≥ Heap_chunk_min` и округляет до страницы;
  `caml_page_table_initialize(minor_bytes + major_bytes)`;
  `caml_set_minor_heap_size(...)` (выделяет minor-арену, устанавливает
  `young_start/end/alloc_*`, `young_trigger`, `young_ptr = young_alloc_end`,
  регистрирует её `In_young` в таблице страниц — `minor_gc.c:139-182`);
  устанавливает `caml_percent_free`, `caml_percent_max`, политику аллокации;
  `caml_init_major_heap(major_bsize)` (выделяет первый major-чанк,
  регистрирует его `In_heap`, строит начальный свободный список, устанавливает
  `caml_gc_phase = Phase_idle`, выделяет mark stack — `major_gc.c:1219-1263`);
  устанавливает `caml_major_window` и custom-соотношения.
- **`caml_init_frame_descriptors`** должен идти **после** того, как
  frametable rukaml связаны и присутствуют в `caml_frametable[]`. Если вы
  регистрируете frametable лениво позже, используйте вместо него
  `caml_register_frametable` (`roots_nat.c:173`).
- **`caml_init_signals`** (`signals_nat.c:261-294`) настраивает SIGSEGV-обработчик
  переполнения стека на альтернативном стеке (`SA_ONSTACK | SA_NODEFER`).
  Можно пропустить, если реализуете собственную проверку лимита стека, но тогда
  глубокая рекурсия даст невосстанавливаемый segfault.
- Полный `caml_startup_common` дополнительно вызывает `caml_init_atom_table`
  (только байткод, для нативного можно пропустить), `caml_init_locale`,
  `caml_init_custom_operations`, `caml_init_backtrace`, `caml_debugger_init`,
  `caml_sys_init`, и наконец `caml_start_program(Caml_state)`
  (`amd64.S:474`), входящий в OCaml-код. Чужой хост заменяет последний шаг
  собственным диспетчером в генерируемый rukaml код.

**Вход в генерируемый rukaml код.** Два варианта:

1. **Переиспользовать `caml_start_program`** (`amd64.S:474`): он сохраняет
   callee-saves, загружает `Caml_state` в `%r14`, строит начальную callback-ссылку
   + обработчик исключений, устанавливает `%r15 = young_ptr` и вызывает точку
   входа в `%r12`. Вы укажете на неё rukaml-стаб входа. Это даёт всю
   callback-link/exception-pointer машинерию бесплатно.
2. **Написать собственный trampoline**, воспроизводящий пролог
   `caml_start_program`: сохранить callee-saves, установить `%r14 = Caml_state`,
   поместить callback-ссылку в форме `caml_context` (gc_regs,
   last_return_address, bottom_of_stack), установить
   `%r15 = Caml_state->young_ptr`, установить
   `Caml_state->exception_pointer`, затем прыгнуть в rukaml-код. Вариант 1
   намного менее подвержен ошибкам.

**Аллокация из rukaml-кода.** Генерируйте вызовы `caml_alloc1/2/3/N`
(`amd64.S:413-446`) для minor-аллокации (они обрабатывают триггер GC inline) и
`caml_alloc_shr` (`memory.c:535`) для major-аллокации. Для аллокации со стороны
C используйте `caml_alloc`/`caml_alloc_small` (`alloc.c:35/61`).

**Долгоживущий C / rukaml-код, который не должен пропустить триггеры GC.**
Опрашивайте через `caml_process_pending_actions()` (`signals.c:329`) или
`caml_check_urgent_gc(Val_unit)` (`minor_gc.c:571`) в безопасных точках. Флаг
`caml_something_to_do` + манипуляция `young_limit`
(`caml_set_action_pending`, `signals.c:109-118`) — то, что заставляет следующую
аллокацию попасть в GC.

---

## 6. Каверзы и ловушки при управлении GC из чужого кода

1. **`caml_garbage_collection` можно вызывать только из ассемблерного
   trampoline.** Её комментарий (`signals_nat.c:52-59`) недвусмыслен: она может
   триггерить OCaml-callback'и / переключения контекстов, поэтому должна
   выполняться с полным регистровым + стековым контекстом, который сохраняет
   `caml_call_gc`. Никогда не вызывайте её из произвольного C.

2. **Каждому сайту аллокации нужен дескриптор фрейма.** Если rukaml генерирует
   аллокацию (`caml_alloc*`/`caml_call_gc`) по адресу возврата, для которого в
   `caml_frame_descriptors` нет `frame_descr`, цикл поиска GC
   (`roots_nat.c:293-297`, `signals_nat.c:69-73`) **зацикливается навсегда** (он
   пробирует, пока `d->retaddr == last_return_address`, без случая отказа).
   Это самый вероятный способ зависнуть. Генерируйте дескриптор для *каждого*
   такого сайта или маршрутизируйте через обёртку с дескриптором.

3. **`frame_size` должен быть выровнен до 16 и включать адрес возврата.**
   Обход делает `sp += frame_size & 0xFFFC`, затем читает `*(sp-8)`. Неправильно
   посчитанный фрейм заставляет GC читать мусорный адрес возврата →
   бесконечный цикл или дикий скан. Совпадайте точно с
   `asmcomp/amd64/emit.mlp:71-79`.

4. **Корни в регистрах используют фиксированный порядок `gc_regs`** (§3.2).
   Если регистровый аллокатор rukaml держит живое значение в регистре в точке
   аллокации, оно должно быть перечислено как нечётный `live_ofs`. Забытый
   регистровый корень — классический источник «случайной» порчи: GC собирает
   значение, всё ещё живое в регистре.

5. **Write barrier обязателен для записей в major-heap.** Обычный `mov`
   OCaml-значения в поле major-heap обходит `caml_modify` (`memory.c:617`) и
   ломает и remembered set (major→minor), и корректность фазы маркировки
   (major→major перезапись). Либо генерируйте вызовы `caml_modify`, либо
   инлайните его двухусловную логику.

6. **`caml_memprof_young_trigger` — живая глобальная переменная даже при
   «выключенном» memprof.** `signals.c:239` (`caml_update_young_limit`) и
   `minor_gc.c:546` (`caml_alloc_small_dispatch`) читают её безусловно. Если вы
   выбросите `memprof.c`, должны определить глобальную переменную и держать её
   ≥ `young_alloc_start` (инициализировать в `young_alloc_start` после
   `caml_init_gc`), иначе сравнения ведут себя неправильно.

7. **`caml_globals_inited` гейтит скан статических корней.** Minor-скан
   покрывает `caml_globals[i]` только для `i <= caml_globals_inited`
   (`roots_nat.c:265-267`). Если ваша точка входа не увеличивает
   `caml_globals_inited` по мере инициализации модулей, статические корни
   поздних модулей невидимы для minor-сборок (major-сборки сканируют весь
   `caml_globals`, `roots_nat.c:414`, поэтому баг коварный и поколенческий).

8. **Таблица страниц — классификатор адресов.** `Is_young`/`Is_in_heap`
   (`caml/address_class.h`) консультируются с `caml_page_table`. Всё, что GC
   может разыменовать как значение (minor-арена, major-чанки, статические
   данные), **должно** быть зарегистрировано через `caml_page_table_add` с
   правильным классом, иначе `caml_darken` / `caml_oldify_one` классифицируют
   указатели неверно. `caml_init_gc` регистрирует minor- и major-арены; любые
   статические данные регистрируете вы сами (`init_static`,
   `startup_nat.c:63-70`).

9. **Major-цикл может стартовать только на пустой minor-куче.**
   `caml_gc_dispatch` (`minor_gc.c:475-485`) форсит minor-сборку перед
   major-срезом, когда `caml_gc_phase == Phase_idle`. Не пытайтесь стартовать
   major-цикл вручную, пока minor-куча грязная.

10. **`young_ptr` живёт в `%r15` и является указателем аллокации.** Код rukaml
    должен обращаться с `%r15` как с bump-указателем GC (callee-saved по
    соглашению через OCaml-вызовы). C-код, аллоцирующий, должен идти через
    `caml_alloc_small`/`caml_alloc`, чтобы `young_ptr` и `young_limit` оставались
    согласованными; ручное `subq $N, %r15` без проверки лимита пропускает
    триггеры GC.

11. **Указатель на исключение / callback-ссылка встроены в стек.**
    `Caml_state->exception_pointer` указывает внутрь текущего стека
    (`amd64.S:491-495`); поднятие исключения срезает стек до него
    (`caml_raise_exn`, `amd64.S:524-553`). Если rukaml реализует собственную
    модель исключений, она должна либо интегрироваться с этой (push/pop
    обработчика), либо всегда держать `exception_pointer` валидным, иначе
    `caml_raise_*` испортит стек.

12. **`caml_stash_backtrace` ссылается из `amd64.S` безусловно на этапе
    линковки** (`amd64.S:547,586`), хотя *вызывается* только когда
    `backtrace_active != 0`. Если выбросите `backtrace_nat.c`, предоставьте
    no-op `caml_stash_backtrace(value,uintnat,char*,char*)`, иначе линковка
    упадёт.

13. **Предположение об одном потоке реально, а не просто флаг конфигурации.**
    Рантайм 4.14 всё ещё несёт domain/lock-каркас, но GC не потокобезопасен
    без `caml_domain_state`-локирования, которое даёт systhreads. Оставайтесь
    однопоточными; не вызывайте GC из второго OS-потока без полной domain-машины.

14. **`Caml_state` — глобальный указатель, а не thread-local, в этой сборке.**
    Всё состояние GC висит на `Caml_state` (`domain.c:22`). Ассемблер
    обращается к нему через `%r14` (`amd64.S:122`), который
    `caml_start_program`/`caml_c_call`/callback'и загружают. Любой rukaml-код,
    вызывающий GC, должен иметь установленный `%r14` (или идти через
    trampoline, устанавливающий его).

15. **Размер `caml_init_frame_descriptors`.** Хеш-таблица размером
    `2 * num_descr` (`roots_nat.c:146-147`). Если регистрируете огромное число
    frametable инкрементно через `caml_register_frametable`, таблица
    перехешируется при росте (`roots_nat.c:136-155`) — корректно, но не
    бесплатно. Когда возможно, пакетируйте дескрипторы в `caml_frametable[]`
    перед единственным вызовом `caml_init_frame_descriptors`.

16. **Режим no-naked-pointers vs режим таблицы страниц.** `caml_darken`
    компилируется двумя способами (`major_gc.c:280-284`): с
    `NO_NAKED_POINTERS` он доверяет тому, что не-heap указатели выглядят как
    чёрные заголовки; иначе проверяет `Is_in_heap`. Сборка по умолчанию
    использует таблицу страниц (`Is_in_heap`), поэтому §6.8 важен. Не смешивайте
    два режима.

---

## 7. Что делает на самом деле rukaml (заметки о реализации)

Этот раздел записывает решения, принятые при фактической интеграции GC
(`back/amd64/`), включая места, где реализация намеренно отклоняется от
«полного» OCaml-контракта, описанного в §3, и каверзы, которые нас кусали.

### 7.1 Точка входа

Точка входа скомпилированной программы называется **`caml_program`** (не
`main`). C-точка входа живёт в **`back/amd64/rukaml_main.c`** (отдельная
транслируемая единица от `rukaml_stdlib.c`, чтобы C-юнит-тест мог линковать
stdlib без конфликтующего `main` — см. §7.10):

```c
int main(int argc, char **argv) {
  rukaml_caml_init(argc, argv);          /* caml_init_domain, caml_parse_ocamlrunparam,
                                             caml_init_frame_descriptors, top_of_stack,
                                             caml_init_gc, caml_init_signals */
  value res = caml_start_program(Caml_state);
  return (int)Int_val(res);
}
```

`caml_start_program` (`amd64.S:474`) переиспользуется дословно: он сохраняет
callee-saves, загружает `Caml_state` в `%r14`, устанавливает
`%r15 = young_ptr`, помещает начальную callback-ссылку + обработчик
исключений и вызывает точку входа. (Тегированный) результат программы
становится кодом выхода процесса.

### 7.2 Каждый вызов rukaml→C идёт через `caml_c_call`

`Frame.emit_c_call` (`amd64_impl.ml`) заменяет каждый голый `call` к C-символу:

```asm
mov r15, [r14+8]      ; синхронизировать alloc ptr с Caml_state->young_ptr
lea rax, [rel target]
call caml_c_call
gc_ret_N:              ; метка адреса возврата -> дескриптор фрейма
```

Две причины:

1. **Вид стека для GC.** Если C-функция (прямо или транзитивно) триггерит GC,
   `bottom_of_stack` / `last_return_address` должны описывать стек, как его
   видит OCaml-сторона. `caml_c_call` устанавливает `bottom_of_stack = rsp` и
   `last_return_address` — адрес возврата *в OCaml-вызывающий*, поэтому сам
   C-фрейм находится **ниже** `bottom_of_stack` и никогда не обходится; обход
   идёт вверх через OCaml-фреймы над ним.
2. **Синхронизация `r15`.** rukaml аллоцирует через C (`caml_alloc`), который
   продвигает `Caml_state->young_ptr`, но не `%r15`. `caml_c_call` записывает
   `%r15` обратно в `young_ptr` при входе, поэтому мы сначала перезагружаем
   `r15` из `young_ptr`; иначе следующая ассемблерная аллокация дважды
   аллоцировала бы слова, уже потреблённые C-аллокацией.

Вызовы других rukaml-функций (OCaml-стороны) используют `Frame.emit_call` —
обычный `call` + метка адреса возврата (их фреймы обходятся через
дескрипторы).

### 7.3 Грубы́е дескрипторы фреймов (намеренное отклонение от §3.2)

«Полный» контракт (§3.2) просит *точных* `live_ofs`: только те слоты/регистры,
которые реально держат живые значения. Вместо этого rukaml генерирует
**грубы́й** дескриптор: **каждый чётный слот стека** фрейма — корень, а
**корней в регистрах нет**.

```ocaml
(* Frame.record, amd64_impl.ml *)
let fs = max 16 (d + 8) in                 (* точный размер фрейма, кратный 8 *)
let nslots = max 0 (fs / 8 - 1) in
let stack_ofs = List.init nslots (fun i -> i * 8) in
descs := { retaddr_label; frame_size = fs; live_ofs = stack_ofs } :: !descs
```

Размер фрейма должен быть **точным**, а не округлённым вверх: обход
продвигает `sp` на `frame_size & 0xFFFC`, затем читает следующий адрес
возврата по адресу `sp - 8`. Слишком большой фрейм заставляет обход читать
мусорный адрес возврата (§6.3).

Почему нет корней в регистрах: корень в регистре сканируется через
`Caml_state->gc_regs[ofs >> 1]`, но `gc_regs` заполняется только
`caml_call_gc` (trampoline аллокации). Точки аллокации rukaml — C-вызовы,
вошедшие через `caml_c_call`, который **не** заполняет `gc_regs` — корень в
регистре разыменовал бы `NULL`. Грубы́е корни в стеке звучны *при условии
двух инвариантов*:

- **I1.** Каждое живое OCaml-значение присутствует в `rbp`-относительном
  слоте стека в каждой точке аллокации (значение, скопированное в
  caller-saved регистр для C-вызова, всё ещё находится в своём слоте).
- **I2.** Каждый слот стека, который может сканировать GC, содержит либо
  валидное значение, либо `Val_unit` (0) — **никогда не неинициализированный
  мусор**. См. §7.4.

Цена — сканирование мёртвых слотов (каждый читается и тестируется
`caml_oldify_one` / `caml_darken`); выгода — кодогенерации никогда не нужно
отслеживать живость через точки аллокации.

### 7.4 Убийственная каверза: грубое сканирование + неинициализированные слоты = порча кучи

**Симптом.** `gc.run_gc_many_times` падал с segfault в major sweep
(`bf_remove` ← `bf_merge_block` ← `sweep_slice` ← `caml_major_collection_slice`
← `caml_gc_dispatch` ← `caml_minor_collection`). В major free list оказалось
~30 блоков `wosize=0 tag=27` (заголовок `0x31b`) — невозможные размеры
аллокации, т.е. **мусор, промотированный как будто это молодой блок**.

**Причина.** При грубом `live_ofs` `caml_oldify_one` читает *каждый* слот стека
как кандидата в корень. Слоты, никогда не записанные, держат устаревший
стековой мусор. Если этот мусор чётный, выровнен на 8 и внутри young-арены,
GC верит, что это молодой блок, и «промотирует» его в major-heap — копируя
ложный заголовок в major-блок и портя free list. В сборке без `DEBUG`
`CAMLassert_young_header` — no-op, поэтому мусор промотируется без проверки.
(Большая minor-куча **не** помогает: триггер — один отравленный слот, а не
объём промоций.)

**Исправление.** Обнулять каждый локальный слот в прологе функции
(`allocate_locals`, `amd64_impl.ml`), чтобы любой сканируемый мусор был
`Val_unit` — immediate, который GC игнорирует:

```asm
mov rax, N            ; N = число локальных слотов (включая padding)
mov r8, rsp
xor edx, edx
zero_locals_K:
  mov [r8], rdx
  add r8, 8
  dec rax
  jnz zero_locals_K
```

Это инвариант **I2** из §7.3. Дешево (одно сохранение на слот, один раз на
вызов) и делает грубое сканирование звучным. Если rukaml когда-нибудь перейдёт
на *точные* дескрипторы, это обнуление можно убрать.

**Урок.** Грубое (консервативное) сканирование корней звучно ровно настолько,
насколько гарантировано, что «не-корневая» память не может маскироваться под
указатель на кучу. Собственный бэкенд OCaml не нуждается в этом, потому что
его дескрипторы точны; чужой компилятор, взявший грубый shortcut, **должен**
инициализировать свои слоты стека.

### 7.5 `caml_frametable` должен включать собственный frametable рантайма

`caml_frametable` — завершённый нулём массив указателей на frametable. Обход
завершается, когда попадает в дескриптор с `frame_size == 0xFFFF` (sentinel
callback-ссылки) — а этот дескриптор живёт в
**`caml_system__frametable`**, генерируемом вендоренным `amd64.S`. Он помечает
адрес возврата внутри `caml_start_program` (верх программы). Если
`caml_frametable` перечисляет только собственный frametable rukaml, обход
достигает адреса возврата `caml_start_program`, не находит дескриптора и
**зацикливается навсегда** (поиск не имеет случая отказа, §6.2).
`Frame.emit_frametable` поэтому всегда генерирует:

```asm
caml_frametable:
  dq frametable                  ; собственный (если есть)
  dq caml_system__frametable     ; sentinel 0xFFFF — ОБЯЗАТЕЛЬНО
  dq 0
```

### 7.6 Конфликт типа `value` (и обход через ручные объявления)

Заголовки OCaml определяют `value` как целочисленное слово
(`typedef intnat value`); stdlib rukaml определяет его как указатель
(`typedef uint64_t *value`). Включить заголовки OCaml в `rukaml_stdlib.c`
невозможно. Вместо этого точки входа рантайма **объявляются вручную**
(ABI-совместимо — оба pointer-sized слова):

```c
extern value caml_alloc(int wosize, int tag);
extern value caml_start_program(struct caml_domain_state *);
extern void caml_init_gc(uintnat, uintnat, uintnat, uintnat, uintnat,
                         uintnat, uintnat, uintnat, uintnat, uintnat);
/* ... */
```

Последствия:

- Доступ к полям структуры `Caml_state` должен использовать **хардкодные
  смещения** (например, `top_of_stack` по байтовому смещению 200, проверено
  против `domain_state.tbl` 4.14.2). Хрупко между версиями OCaml — перепроверять
  при обновлении.
- Код, которому нужны заголовки OCaml (например, чтение `Caml_state->stat_*`),
  должен жить в отдельной транслируемой единице, компилируемой **внутри**
  вендоренного GC (`ocaml_gc/`), где заголовки доступны. Это
  `ocaml_gc/rukaml_gc_stats.c` (§7.8).

### 7.7 Линковочные заглушки (`back/amd64/caml_stubs.c`)

Вендоренный GC ссылается на несколько символов, принадлежащих остальной части
рантайма OCaml (не GC как таковой). Поскольку тестовый набор не упражняет
исключения или C→OCaml callback'и, `caml_stubs.c` предоставляет минимальные
определения:

- константы `caml_exn_*` (12 штук, обычно в `fail_nat.c`);
- `caml_apply2` / `caml_apply3` (используются `caml_callback2/3_asm`);
- `caml_globals[] = {0}` и `caml_globals_map[] = {0}` (таблицы статических
  корней; у rukaml нет OCaml-статических данных, поэтому они остаются пустыми
  — см. §6.7).

Их нужно заменить на настоящие реализации перед использованием исключений или
C→OCaml callback'ов.

### 7.8 Статистика GC

`ocaml_gc/rukaml_gc_stats.c` (компилируется как часть вендоренного GC, поэтому
может включать заголовки OCaml) предоставляет счётчики сборок:

```c
void rukaml_gc_get_stats(unsigned long *minor_collections,
                         unsigned long *major_collections);
```

`rukaml_gc_print_stats` (в `rukaml_stdlib.c`) печатает:

```
GC statistics
Total allocations: N(words)
Minor collections: M
Major collections: K
```

`Total allocations` — **счётчик со стороны rukaml**
(`rukaml_total_allocated_words`), инкрементируемый в `rukaml_alloc_block` /
`rukaml_alloc_block_major`. Собственный `stat_minor_words` GC OCaml считает
только слова, уже сметённые minor-сборкой (он опускает слова, всё ещё
выдающиеся в young-арене), поэтому это не стабильная величина «всего
аллоцировано».

### 7.9 Пенсион legacy двухбанкового компактора

Старый сборщик (`dfs`, `is_old_bank`, `is_backup_bank`, поля `main_bank` /
`backup_bank`, `HEAP_SIZE`, макросы цвета) удалён из
`back/amd64/rukaml_stdlib.c`. Старый реестр статических корней
(`add_gc_static_root` и друзья) тоже удалён: его вызовы теперь используют
`caml_register_global_root` напрямую (например, `rukaml_init_argv`
регистрирует `rukaml_sys_argv` как глобальный C-корень). Бэкенд rv64
сохраняет свою копию старого сборщика (нетронут, вне области).

### 7.10 C-юнит-тест

`back/amd64/stdlib_cunit.{c,t}` — CUnit-тест `rukaml_print_int`. Он был
отключён во время замены GC и затем включён обратно. Пришлось изменить три
вещи:

1. **`main` вынесен из stdlib.** Тест линкует `rukaml_stdlib.o` и предоставляет
   собственный `main` CUnit, поэтому stdlib не должен определять `main`. C-точка
   входа теперь живёт в `back/amd64/rukaml_main.c` (§7.1); скомпилированные
   программы линкуют `rukaml_main.o` рядом с `rukaml_stdlib.o`.
2. **Тест инициализирует рантайм.** Он вызывает `rukaml_caml_init` перед
   аллокацией, чтобы у `caml_alloc` (через `rukaml_alloc_closure`) был живой
   `Caml_state`. C-сторонний `caml_alloc` работает без указателя аллокации
   `%r15` (он управляет `Caml_state->young_ptr` напрямую); `%r15` нужен только
   ассемблерному пути `caml_alloc1/2/3/N`.
3. **Заглушки подрезаны.** Тест линкует настоящий `ocaml_gc.a` +
   `caml_stubs.o`, поэтому старые заглушки `caml_exn_*` / `caml_apply2/3` /
   `caml_globals` (которые теперь дублировали бы настоящие символы) были
   удалены. Он всё ещё предоставляет `caml_program` (ссылается по имени из
   `caml_start_program`) и `caml_frametable`.

**Потенциальный upstream-баг, найденный таким образом.** `caml_frametable`
должен быть **непустым**: `caml_init_frame_descriptors` строит из него связный
список, а `init_frame_descriptors` (`roots_nat.c:159`) разыменовывает хвост
списка, который равен NULL для пустой таблицы. Настоящие программы этого не
попадают (рантайм всегда поставляет frametable), но тест попадает, поэтому он
поставляет один frametable с нулём дескрипторов. Вендоренный GC оставлен без
патча.

### 7.11 Отладочная инструментация

Вендоренные GC-файлы сохранены **байт-в-байт идентичными upstream 4.14.2**
(проверено `diff` против `ocaml-4.14.2/runtime/`); единственное добавление —
`ocaml_gc/rukaml_gc_stats.c` (§7.8). Во время разработки в `roots_nat.c`
(obход стека), `major_gc.c` / `memory.c` (sweep + лог аллокаций) и
`freelist.c` временно добавлялись управляемые `RUKAML_DBG_*` принты для
диагностики §7.4; они были удалены, как только причина найдена, чтобы
вендоренное дерево оставалось дружелюбным к обновлениям. Сторонние
`RUKAML_FRAME_DEBUG` (бухгалтерия дескрипторов фреймов в `amd64_impl.ml`) и
принт `RUKAML_DBG_CCALL` в `rukaml_stdlib.c` остаются как дешёвые
env-управляемые диагностики.

---

## Быстрая справка: символы, к которым реально обращается чужой хост

| Назначение | Символ | Определён в |
|---|---|---|
| Инициализация состояния домена | `caml_init_domain` | `domain.c:24` |
| Инициализация дескрипторов фреймов | `caml_init_frame_descriptors` | `roots_nat.c:165` |
| Инициализация куч | `caml_init_gc` | `gc_ctrl.c:678` |
| Инициализация сигналов | `caml_init_signals` | `signals_nat.c:261` |
| Вход в OCaml/rukaml-код | `caml_start_program` | `amd64.S:474` |
| Minor-аллокация (ассемблер) | `caml_alloc1/2/3/N` | `amd64.S:413-446` |
| Major-аллокация (C) | `caml_alloc_shr` | `memory.c:535` |
| C-аллокация | `caml_alloc` / `caml_alloc_small` | `alloc.c:35/61` |
| Write barrier | `caml_modify` | `memory.c:617` |
| Регистрация глобального C-корня | `caml_register_global_root` | `globroots.c:71` |
| Опрос отложенных действий GC | `caml_process_pending_actions` | `signals.c:329` |
| Проверка срочного GC | `caml_check_urgent_gc` | `minor_gc.c:571` |
| Хук дополнительных корней | `caml_scan_roots_hook` | `roots_nat.c:36` |
| Форсировать minor-сборку | `caml_minor_collection` | `minor_gc.c:565` |

