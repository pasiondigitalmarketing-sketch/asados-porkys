create or replace function public.create_pos_pending_sale(p_items jsonb, p_payment_method text)
returns uuid
language plpgsql
security definer
set search_path to 'public', 'pg_temp'
as $function$
declare
  v_sale_id uuid := gen_random_uuid();
  v_subtotal integer := 0;
  v_item jsonb;
  v_product public.products%rowtype;
  v_qty numeric;
  v_line integer;
begin
  if not public.is_admin() then raise exception 'Acceso denegado'; end if;
  if p_payment_method not in ('efectivo','transferencia','tarjeta','otro') then raise exception 'Método de pago inválido'; end if;
  if jsonb_typeof(p_items) <> 'array' or jsonb_array_length(p_items) = 0 then raise exception 'El pedido no tiene productos'; end if;

  insert into public.sales(id, source, status, delivery_type, delivery_fee_cop, subtotal_cop, total_cop, payment_method, confirmed_at, created_by)
    values(v_sale_id, 'local', 'pending', 'Caja presencial', 0, 0, 0, p_payment_method, null, auth.uid());

  for v_item in select value from jsonb_array_elements(p_items) loop
    select * into v_product from public.products where id = (v_item->>'product_id')::uuid and active;
    if not found then raise exception 'Producto no disponible'; end if;
    v_qty := (v_item->>'quantity')::numeric;
    if v_qty <= 0 then raise exception 'Cantidad inválida'; end if;
    v_line := round(v_product.price_cop * v_qty)::integer;
    v_subtotal := v_subtotal + v_line;
    insert into public.sale_items(sale_id, product_id, product_name, quantity, unit_price_cop, line_total_cop)
      values(v_sale_id, v_product.id, v_product.name, v_qty, v_product.price_cop, v_line);
  end loop;

  update public.sales set subtotal_cop = v_subtotal, total_cop = v_subtotal where id = v_sale_id;
  return v_sale_id;
end $function$;

create or replace function public.confirm_pending_sale(p_sale_id uuid, p_payment_method text)
returns void
language plpgsql
security definer
set search_path to 'public', 'pg_temp'
as $function$
declare
  v_sale public.sales%rowtype;
  v_item record;
  v_product public.products%rowtype;
  v_note text;
begin
  if not public.is_admin() then raise exception 'Acceso denegado'; end if;
  select * into v_sale from public.sales where id = p_sale_id for update;
  if not found or v_sale.source not in ('web_whatsapp','local') or v_sale.status <> 'pending' then raise exception 'Pedido pendiente no disponible para confirmar'; end if;
  if p_payment_method not in ('efectivo','transferencia','tarjeta','otro') then raise exception 'Método de pago inválido'; end if;

  v_note := case when v_sale.source = 'local' then 'Venta de caja confirmada: ' else 'Pedido web confirmado: ' end;
  for v_item in select * from public.sale_items where sale_id = p_sale_id order by product_id loop
    if v_item.product_id is null then raise exception 'El producto % ya no está disponible', v_item.product_name; end if;
    select * into v_product from public.products where id = v_item.product_id and active for update;
    if not found then raise exception 'El producto % ya no está disponible', v_item.product_name; end if;
    if v_product.recipe_managed then
      perform public.consume_recipe_ingredients(v_product.id, v_item.quantity, p_sale_id, v_note || v_product.name);
    else
      update public.products set stock_qty = stock_qty - v_item.quantity, updated_at = now()
        where id = v_product.id and stock_qty >= v_item.quantity;
      if not found then raise exception 'Inventario insuficiente para %', v_item.product_name; end if;
      insert into public.inventory_movements(product_id, movement_type, quantity_change, note, sale_id, created_by)
        values(v_product.id, 'sale', -v_item.quantity, v_note || v_product.name, p_sale_id, auth.uid());
    end if;
  end loop;

  update public.sales set status = 'confirmed', payment_method = p_payment_method, confirmed_at = now() where id = p_sale_id;
end $function$;

create or replace function public.cancel_pending_sale(p_sale_id uuid)
returns void
language plpgsql
security definer
set search_path to 'public', 'pg_temp'
as $function$
begin
  if not public.is_admin() then raise exception 'Acceso denegado'; end if;
  update public.sales set status = 'cancelled'
    where id = p_sale_id and source in ('web_whatsapp','local') and status = 'pending';
  if not found then raise exception 'Pedido pendiente no encontrado'; end if;
end $function$;

revoke all on function public.create_pos_pending_sale(jsonb, text) from public, anon;
grant execute on function public.create_pos_pending_sale(jsonb, text) to authenticated;
