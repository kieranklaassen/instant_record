class ProbeController < ApplicationController
  def up
    head :ok
  end

  def orders
    render json: Order.pluck(:name)
  end

  def products
    render json: Product.order(:name).map { |product| { name: product.name, owner: product.owner } }
  end
end
