create or replace function public.void_confirmed_sale(p_sale_id uuid, p_reason text)
returns void
language plpgsql
security definer
set search_path to 'public', 'pg_temp'
as $function$
declare
  v_sale public.sales%rowtype;
  v_item record;
  v_product public.products%rowtype;
  v_recipe record;
  v_qty numeric;
  v_note text;
begin
  if not public.is_admin() then raise exception 'Acceso denegado'; end if;
  if p_reason is null or char_length(btrim(p_reason)) not between 1 and 250 then
    raise exception 'Escribe un motivo de anulación (máximo 250 caracteres)';
  end if;

  select * into v_sale from public.sales where id = p_sale_id for update;
  if not found or v_sale.status <> 'confirmed' then
    raise exception 'Solo se pueden anular ventas confirmadas';
  end if;
  if exists(select 1 from public.expenses where refunded_sale_id = p_sale_id) then
    raise exception 'Esta venta ya tiene una devolución; no se puede anular también';
  end if;

  v_note := 'Anulación de venta (' || btrim(p_reason) || ')';
  for v_item in select * from public.sale_items where sale_id = p_sale_id order by product_id loop
    if v_item.product_id is null then
      raise exception 'No se puede devolver al inventario el producto %', v_item.product_name;
    end if;
    select * into v_product from public.products where id = v_item.product_id for update;
    if not found then raise exception 'No se encuentra el producto %', v_item.product_name; end if;

    if v_product.recipe_managed then
      for v_recipe in
        select pri.ingredient_id, pri.quantity_per_sale, ing.average_cost_cop_per_unit
        from public.product_recipe_items pri
        join public.inventory_ingredients ing on ing.id = pri.ingredient_id
        where pri.product_id = v_product.id
      loop
        v_qty := v_recipe.quantity_per_sale * v_item.quantity;
        update public.inventory_ingredients set stock_qty = stock_qty + v_qty, updated_at = now()
          where id = v_recipe.ingredient_id;
        insert into public.ingredient_movements(ingredient_id, movement_type, quantity_change, unit_cost_cop, note, sale_id, created_by)
          values(v_recipe.ingredient_id, 'adjustment', v_qty, coalesce(v_recipe.average_cost_cop_per_unit, 0), v_note || ': ' || v_product.name, p_sale_id, auth.uid());
      end loop;
    else
      update public.products set stock_qty = stock_qty + v_item.quantity, updated_at = now()
        where id = v_product.id;
      insert into public.inventory_movements(product_id, movement_type, quantity_change, note, sale_id, created_by)
        values(v_product.id, 'adjustment', v_item.quantity, v_note || ': ' || v_product.name, p_sale_id, auth.uid());
    end if;
  end loop;

  update public.sales set status = 'cancelled' where id = p_sale_id;
end $function$;

revoke all on function public.void_confirmed_sale(uuid, text) from public, anon;
grant execute on function public.void_confirmed_sale(uuid, text) to authenticated;
