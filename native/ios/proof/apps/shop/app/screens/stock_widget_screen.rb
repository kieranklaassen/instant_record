class StockWidgetScreen < InstantRecord::Native::Widget
  def body
    stat_tile "Stock", Product.count.to_s, note: "products", icon: "shippingbox"
    tile_opens "catalog"
  end
end
