class OrdersController < ApplicationController
  def index
    @orders = Order.where(state: "open").order(:name)
  end

  def done
    @orders = Order.where(state: "done").order(:name)
  end

  def show
    @order = Order.find(params[:id])
  end

  def new
  end

  def create
    order = Order.create!(name: params[:name])
    redirect_to order_path(order), notice: "Order saved"
  end

  def destroy
    Order.find(params[:id]).destroy!
    redirect_to orders_path, status: :see_other
  end
end
